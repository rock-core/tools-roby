# frozen_string_literal: true

require "gtk4"
require "roby/gtk/application"
require "roby/gtk/chronicle_widget"

module Roby
    module GTK
        # Integration of a {ChronicleWidget} to use with a {PlanRebuilderWidget}
        class ChronicleView < Gtk::Window
            # The underlying ChronicleWidget instance
            attr_reader :chronicle
            # The history widget instance
            attr_reader :history_widget

            PLAY_STEP = 0.1

            def initialize(history_widget, _parent = nil)
                super()
                self.application = Roby::GTK.application if Roby::GTK.application
                @history_widget = history_widget

                @chronicle = ChronicleWidget.new
                @chronicle.on_selected_time = ->(time) { history_widget.seek(time) }
                @chronicle.add_tasks_info(*history_widget.tasks_info)

                box = Gtk::Box.new(:vertical, 0)
                box.append(build_menu_bar)
                box.append(@chronicle)
                set_child(box)

                set_default_size(500, 300)
                updateWindowTitle
            end

            def window_title
                title
            end

            def window_title=(value)
                self.title = value
            end

            def addedSnapshot(cycle)
                chronicle.add_tasks_info(*history_widget.tasks_info_of_snapshot(cycle))
            end

            def play
                @play_timer = GLib::Timeout.add(Integer(1000 * PLAY_STEP)) do
                    step
                    true
                end
            end

            def step
                if chronicle.display_time == chronicle.current_time
                    return
                end

                new_time = chronicle.display_time + PLAY_STEP
                if new_time >= chronicle.current_time
                    new_time = chronicle.current_time
                end
                chronicle.setDisplayTime(new_time)
            end

            def stop
                if @play_timer
                    GLib::Source.remove(@play_timer)
                    @play_timer = nil
                end
            end

            def updateWindowTitle
                self.window_title =
                    if (parent_title = history_widget.window_title)
                        "#{parent_title}: Chronicle"
                    else
                        "roby-display: Chronicle"
                    end
            end

            def update_time_range(start_time, current_time)
                chronicle.update_time_range(start_time, current_time)
            end

            def update_display_time(display_time)
                chronicle.update_display_time(display_time)
            end

            def setDisplayTime(time)
                unless chronicle.base_time
                    chronicle.update_base_time(history_widget.start_time)
                    chronicle.update_current_time(history_widget.current_time)
                end
                @chronicle.setDisplayTime(time)
            end

            def setCurrentTime(time)
                unless chronicle.base_time
                    chronicle.update_base_time(history_widget.start_time)
                    chronicle.update_current_time(history_widget.current_time)
                end
                @chronicle.setCurrentTime(time)
            end

            # Save view configuration
            def save_options
                result = {}
                result["show_mode"] = chronicle.show_mode
                result["sort_mode"] = chronicle.sort_mode
                result["time_scale"] = chronicle.time_scale
                result["restrict_to_jobs"] = chronicle.restrict_to_jobs?
                result
            end

            # Apply saved configuration
            def apply_options(options)
                if (scale = options["time_scale"])
                    chronicle.time_scale = scale
                end
                if (mode = options["show_mode"]) && (@act_show[mode])
                    @act_show[mode].active = true
                end
                if (mode = options["sort_mode"]) && (@act_sort[mode])
                    @act_sort[mode].active = true
                end
                if options["restrict_to_jobs"]
                    @restrict_to_jobs_btn.active = true
                end
            end

            private

            def build_menu_bar
                bar = Gtk::Box.new(:horizontal, 4)

                @btn_play = Gtk::Button.new(label: "Play")
                @btn_play.signal_connect("clicked") do
                    if @play_timer
                        stop
                        @btn_play.label = "Play"
                    else
                        play
                        @btn_play.label = "Stop"
                    end
                end
                bar.append(@btn_play)

                bar.append(build_menu_button("Sort", sort_options))
                bar.append(build_menu_button("Show", show_options))

                spacer = Gtk::Box.new(:horizontal, 0)
                spacer.set_hexpand(true)
                bar.append(spacer)

                @restrict_to_jobs_btn = Gtk::CheckButton.new
                @restrict_to_jobs_btn.label = "Restrict to jobs"
                @restrict_to_jobs_btn.signal_connect("toggled") do |widget|
                    chronicle.restrict_to_jobs = widget.active?
                end
                bar.append(@restrict_to_jobs_btn)

                @filter_box = Gtk::Entry.new
                @filter_box.set_placeholder_text("Filter")
                @filter_box.signal_connect("changed") do |widget|
                    text = widget.text.to_s
                    if text.empty?
                        chronicle.filter = nil
                    else
                        chronicle.filter = Regexp.new(text.split(" ").join("|"))
                    end
                end
                bar.append(@filter_box)

                @filter_out_box = Gtk::Entry.new
                @filter_out_box.set_placeholder_text("Filter out")
                @filter_out_box.signal_connect("changed") do |widget|
                    text = widget.text.to_s
                    if text.empty?
                        chronicle.filter_out = nil
                    else
                        chronicle.filter_out = Regexp.new(text.split(" ").join("|"))
                    end
                end
                bar.append(@filter_out_box)

                bar
            end

            def build_menu_button(label, options)
                button = Gtk::MenuButton.new
                button.label = label
                popover = Gtk::Popover.new
                box = Gtk::Box.new(:vertical, 2)
                options.each { |child| box.append(child) }
                popover.set_child(box)
                button.set_popover(popover)
                button
            end

            def sort_options
                @act_sort = {}
                leader = nil
                { "Start time" => :start_time, "Last event" => :last_event }
                    .each do |text, value|
                        check = Gtk::CheckButton.new
                        check.label = text
                        check.set_group(leader) if leader
                        leader ||= check
                        check.signal_connect("toggled") do |widget|
                            if widget.active?
                                @chronicle.sort_mode = value
                                @chronicle.queue_draw
                            end
                        end
                        @act_sort[value] = check
                    end
                @act_sort[:start_time].active = true
                @act_sort.values
            end

            def show_options
                @act_show = {}
                leader = nil
                { "All" => :all, "Running" => :running, "Current" => :current }
                    .each do |text, value|
                        check = Gtk::CheckButton.new
                        check.label = text
                        check.set_group(leader) if leader
                        leader ||= check
                        check.signal_connect("toggled") do |widget|
                            if widget.active?
                                @chronicle.show_mode = value
                                @chronicle.setDisplayTime
                            end
                        end
                        @act_show[value] = check
                    end
                @act_show[:all].active = true
                @act_show.values
            end
        end
    end
end
