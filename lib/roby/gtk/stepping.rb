# frozen_string_literal: true

require "gtk4"
require "roby/gtk/application"
require "roby/droby/plan_rebuilder"

module Roby
    module GTK
        # GUI dialog that allows to display plans step-by-step instead of
        # cycle-by-cycle
        class Stepping < Gtk::Window
            attr_reader :plan, :logfile, :plan_rebuilder

            # Create a step-by-step replay starting at the beginning of a cycle
            # in the log stream
            #
            # @param main_widget this widget's parent
            # @param [DRoby::RebuiltPlan] plan the plan into which the replay is
            #   done. Most of the time it will be the plan that is being
            #   displayed
            # @param [DRoby::Logfile::Reader] logfile the log file
            # @param [Integer] starting_cycle the ID of the cycle at which to
            #   start stepping
            def initialize(main_widget, plan, logfile, starting_cycle)
                super()
                self.application = Roby::GTK.application if Roby::GTK.application
                @main_widget = main_widget
                @plan = plan
                plan.clear
                @plan_rebuilder = DRoby::PlanRebuilder.new(plan: plan)
                @logfile = logfile
                plan_rebuilder_widget_class.analyze(
                    plan_rebuilder, logfile, until_cycle: starting_cycle - 1
                )

                @main_widget.redraw

                @current_cycle_data = []
                @current_cycle_position = 0
                @current_cycle_size = 0
                unless logfile.eof?
                    @current_cycle_data = logfile.load_one_cycle
                    @current_cycle_position = 0
                    @current_cycle_size = @current_cycle_data.size / 4
                end

                build_ui
                display_current_position
            end

            # Emulate the modal behavior of Qt::Dialog#exec
            def exec
                loop = GLib::MainLoop.new(nil, false)
                signal_connect("close-request") do
                    loop.quit
                    false
                end
                present
                loop.run
            end

            def display_current_position
                @index_label.text = @current_cycle_position.to_s
                @index_count_label.text = @current_cycle_size.to_s
                @cycle_label.text = @plan_rebuilder.cycle_index.to_s
                @cycle_count_label.text = @logfile.index.cycle_count.to_s
                @time_label.text = @plan_rebuilder.current_time.to_hms
            end

            def step_forward
                plan_rebuilder.clear_integrated
                @plan_rebuilder.plan.clear_integrated
                until logfile.eof?
                    while @current_cycle_data.empty?
                        @current_cycle_data = logfile.load_one_cycle
                        @current_cycle_position = 0
                        @current_cycle_size = @current_cycle_data.size / 4
                    end

                    until @current_cycle_data.empty?
                        data = []
                        4.times do
                            data << @current_cycle_data.shift
                        end
                        @current_cycle_position += 1

                        plan_rebuilder.process_one_cycle(data)
                        if plan_rebuilder.has_event_propagation_updates? ||
                           plan_rebuilder.has_structure_updates?
                            plan_rebuilder.clear_changes
                            return
                        end
                    end
                end
            ensure
                display_current_position
                @main_widget.redraw
            end

            private

            def plan_rebuilder_widget_class
                Roby::GTK::PlanRebuilderWidget
            end

            def build_ui
                set_title("Stepping")
                set_modal(true)
                set_default_size(356, 78)

                grid = Gtk::Grid.new
                grid.set_column_spacing(4)
                grid.set_row_spacing(2)

                @btn_next = Gtk::Button.new(label: "Next")
                @btn_next.set_size_request(60, 60)
                @btn_next.signal_connect("clicked") { step_forward }
                grid.attach(@btn_next, 0, 0, 1, 3)

                @index_label = Gtk::Label.new("0")
                @cycle_label = Gtk::Label.new("0")
                @index_count_label = Gtk::Label.new("/0")
                @cycle_count_label = Gtk::Label.new("/0")
                @time_label = Gtk::Label.new("")

                grid.attach(Gtk::Label.new("Index"), 1, 0, 1, 1)
                grid.attach(@index_label, 2, 0, 1, 1)
                grid.attach(@index_count_label, 3, 0, 1, 1)
                grid.attach(Gtk::Label.new("Cycle"), 1, 1, 1, 1)
                grid.attach(@cycle_label, 2, 1, 1, 1)
                grid.attach(@cycle_count_label, 3, 1, 1, 1)
                grid.attach(Gtk::Label.new("Time:"), 1, 2, 1, 1)
                grid.attach(@time_label, 2, 2, 2, 1)

                set_child(grid)
            end
        end
    end
end
