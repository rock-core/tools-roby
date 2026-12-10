# frozen_string_literal: true

require "gtk4"
require "roby/gtk/application"
require "roby/droby/plan_rebuilder"
require "roby/droby/logfile/reader"
require "roby/gtk/stepping"

module Roby
    module GTK
        # This widget displays information about the event history in a list,
        # allowing to switch between the "important events" in this history
        class PlanRebuilderWidget < Gtk::Box
            class << self
                # Whether the alternate-row CSS provider has been installed
                attr_accessor :row_style_installed
                alias row_style_installed? row_style_installed
            end

            # The list used to display all the cycles in the history
            attr_reader :list
            # The history, as a mapping from the cycle index to a (time,
            # snapshot, list_row) triple
            attr_reader :history
            # The PlanRebuilder object we use to process the log data
            attr_reader :plan_rebuilder
            # The current plan managed by the widget
            attr_reader :current_plan
            # The underlying log file
            # @return [DRoby::Logfile::Reader]
            attr_reader :logfile
            # The last processed cycle
            # @return [Integer]
            attr_reader :last_cycle

            # Callbacks used in lieu of Qt signals
            attr_accessor :on_info, :on_warn, :on_applied_snapshot
            attr_accessor :on_live_update, :on_source_changed, :on_added_snapshot, :window_title

            def initialize(_parent = nil, plan_rebuilder = nil)
                super(:vertical, 0)

                plan_rebuilder ||= DRoby::PlanRebuilder.new
                @plan_rebuilder = plan_rebuilder
                @history = {}
                @logfile = nil # set by #open
                @current_plan = DRoby::RebuiltPlan.new
                @window_title = nil
                @row_count = 0

                install_row_style

                @list = Gtk::ListBox.new
                @list.set_selection_mode(:single)
                @list.signal_connect("row-selected") do |_listbox, row|
                    on_row_selected(row)
                end
                setup_context_menu

                scrolled = Gtk::ScrolledWindow.new
                scrolled.set_policy(:automatic, :automatic)
                scrolled.set_vexpand(true)
                scrolled.set_child(@list)
                append(scrolled)
            end

            # Info about all tasks known within the stored history
            #
            # @return [(Set<Roby::Task>,Hash<Roby::Task,Roby::Task>)] returns
            #   the set of all tasks stored in the history, as well as a mapping
            #   from job placeholder tasks to the corresponding job task
            def tasks_info
                all_tasks = Set.new
                all_job_info = {}
                history.each_key do |cycle_index|
                    tasks, job_info = tasks_info_of_snapshot(cycle_index)
                    all_tasks.merge(tasks)
                    all_job_info.merge!(job_info)
                end
                [all_tasks, all_job_info]
            end

            # Returns the set of tasks that are present in the given snapshot
            #
            # @return [Set<Roby::Task>]
            def tasks_info_of_snapshot(cycle)
                _, snapshot, * = history[cycle]
                tasks = snapshot.plan.tasks.to_set
                job_info = {}
                tasks.each do |t|
                    if t.kind_of?(Roby::Interface::Job)
                        planned_by_graph = snapshot.plan.task_relation_graph_for(Roby::TaskStructure::PlannedBy)
                        placeholder_task = planned_by_graph.enum_for(:each_out_neighbour, t).first
                        if placeholder_task
                            job_info[placeholder_task] = t
                        end
                    end
                end
                [tasks, job_info]
            end

            # Returns the job information for the given task in the given cycle
            def job_placeholder_of(task, cycle)
                if task.kind_of?(Roby::Interface::Job)
                    _, snapshot, * = history[cycle]
                    task
                        .enum_parent_objects(snapshot.relations[Roby::TaskStructure::PlannedBy])
                        .first
                end
            end

            def add_missing_cycles(count)
                label = Gtk::Label.new
                label.set_markup("<i>[#{count} cycles missing]</i>")
                label.set_xalign(0.0)
                row = Gtk::ListBoxRow.new
                row.set_activatable(false)
                row.set_selectable(false)
                row.set_child(label)
                append_row(row)
            end

            Snapshot = Struct.new :stats, :plan

            def append_to_history
                snapshot = Snapshot.new plan_rebuilder.stats.dup,
                                        DRoby::RebuiltPlan.new
                snapshot.plan.merge(plan_rebuilder.plan)
                if @last_snapshot
                    snapshot.plan.dedupe(@last_snapshot.plan)
                end
                @last_snapshot = snapshot

                cycle = snapshot.stats[:cycle_index]
                time = Time.at(*snapshot.stats[:start]) + snapshot.stats[:actual_start]

                row = Gtk::ListBoxRow.new
                label = Gtk::Label.new("@#{cycle} - #{Roby.format_time(time)}")
                label.set_xalign(0.0)
                row.set_child(label)
                row.instance_variable_set(:@roby_cycle, cycle)
                append_row(row)
                history[cycle] = [time, snapshot, row]
                on_added_snapshot&.call(cycle)
            end

            def on_row_selected(row)
                return unless row

                cycle = row.instance_variable_get(:@roby_cycle)
                return unless cycle
                return unless (entry = history[cycle])

                apply(entry[1])
            end

            def apply(snapshot)
                @display_time = Time.at(*snapshot.stats[:start]) + snapshot.stats[:end]
                @current_plan.clear
                @current_plan.merge(snapshot.plan)
                on_applied_snapshot&.call(@display_time)
            end

            def seek(time)
                result = nil
                history.each_value do |cycle_time, snapshot, _item|
                    if (cycle_time < time) && (!result || result[0] < cycle_time)
                        result = [cycle_time, snapshot]
                    end
                end
                if result
                    apply(result[1])
                end
            end

            def push_cycle(snapshot: true)
                cycle = plan_rebuilder.stats[:cycle_index]
                if last_cycle && (cycle != last_cycle + 1)
                    add_missing_cycles(cycle - last_cycle - 1)
                end
                needs_snapshot =
                    plan_rebuilder.has_structure_updates? ||
                    plan_rebuilder.has_event_propagation_updates?
                if snapshot && needs_snapshot
                    append_to_history
                end
                @last_cycle = cycle
                Time.at(*plan_rebuilder.stats[:start]) + plan_rebuilder.stats[:actual_start]
            end

            def redraw(time = plan_rebuilder.current_time)
                on_applied_snapshot&.call(time)
            end

            # Opens +filename+ and reads the data from there
            def open(filename, index_path: nil)
                @logfile = DRoby::Logfile::Reader.open(filename, index_path: index_path)
                self.window_title = "roby-display: #{filename}"
                on_source_changed&.call
                analyze
                unless history.empty?
                    apply(history[history.keys.min][1])
                end
            end

            # Progress dialog displayed while a log file is being analyzed
            #
            # This replaces the Qt::ProgressDialog used in the original UI.
            # Since the analysis is a synchronous, blocking loop, the dialog is
            # kept responsive by explicitly pumping the GTK main context (see
            # {Roby::GTK.pump_events}) every time its progress is updated.
            class AnalysisProgressDialog
                def initialize
                    @cancelled = false
                    @window = Gtk::Window.new
                    @window.set_title("Analyzing log file")
                    @window.set_modal(true)
                    @window.set_default_size(320, 90)

                    box = Gtk::Box.new(:vertical, 8)
                    box.set_margin_top(12)
                    box.set_margin_bottom(12)
                    box.set_margin_start(12)
                    box.set_margin_end(12)
                    box.append(Gtk::Label.new("Analyzing log file"))

                    @progress_bar = Gtk::ProgressBar.new
                    box.append(@progress_bar)

                    button = Gtk::Button.new(label: "Quit")
                    button.set_halign(:end)
                    button.signal_connect("clicked") { @cancelled = true }
                    box.append(button)

                    @window.set_child(box)
                end

                def show
                    @window.present
                    Roby::GTK.pump_events
                end

                def cancelled?
                    @cancelled
                end

                def update(fraction)
                    @progress_bar.fraction = fraction.clamp(0.0, 1.0)
                    Roby::GTK.pump_events
                end

                def close
                    @window.destroy
                end
            end

            def self.analyze(plan_rebuilder, logfile, until_cycle: nil)
                start_time, end_time = logfile.index.range
                duration = end_time - start_time

                start = Time.now
                puts "log file is #{duration.ceil}s long"

                dialog = nil
                if Roby::GTK.application
                    dialog = AnalysisProgressDialog.new
                    dialog.show
                end

                begin
                    while !logfile.eof? && (!until_cycle || !plan_rebuilder.cycle_index || plan_rebuilder.cycle_index < until_cycle)
                        data = logfile.load_one_cycle
                        plan_rebuilder.process_one_cycle(data)
                        if block_given?
                            needs_snapshot =
                                plan_rebuilder.has_structure_updates? ||
                                plan_rebuilder.has_event_propagation_updates?
                            yield(needs_snapshot, data)
                        end
                        plan_rebuilder.clear_integrated

                        if dialog
                            fraction =
                                if duration > 0 && plan_rebuilder.cycle_start_time
                                    (plan_rebuilder.cycle_start_time - start_time) / duration
                                else
                                    1.0
                                end
                            dialog.update(fraction)
                            Kernel.raise Interrupt if dialog.cancelled?
                        end
                    end
                ensure
                    dialog&.close
                end
                puts format("analyzed log file in %.2fs", Time.now - start)
            end

            def analyze(until_cycle: nil)
                PlanRebuilderWidget.analyze(plan_rebuilder, logfile, until_cycle: until_cycle) do
                    push_cycle
                end
            end

            # Called when the connection to the log server failed, either
            # because it has been closed or because creating the connection
            # failed
            def connection_failed(e, client, options)
                @connection_error = e
                on_warn&.call("connection failed: #{e.message}")
                return if @reconnection_timer

                @connect_client = client.dup
                @connect_options = options.dup
                @reconnection_timer = GLib::Timeout.add(1000) do
                    puts "trying to reconnect to #{@connect_client} #{@connect_options}"
                    if connect(@connect_client, @connect_options)
                        on_info&.call("Connected")
                        @reconnection_timer = nil
                        false
                    else
                        true
                    end
                end
            end

            DEFAULT_REMOTE_POLL_PERIOD = 0.05

            # Displays the data incoming from +client+
            #
            # +client+ is assumed to be a {DRoby::Logfile::Client} instance
            #
            # +update_period+ is, in seconds, the period at which the
            # display will check whether there is new data on the port.
            def connect(client, options = {})
                options = Kernel.validate_options options,
                                                  port: DRoby::Logfile::Server::DEFAULT_PORT,
                                                  update_period: DEFAULT_REMOTE_POLL_PERIOD

                hostname = nil
                if client.respond_to?(:to_str)
                    self.window_title = "roby-display: #{client}"
                    on_source_changed&.call

                    begin
                        hostname = client
                        client = DRoby::Logfile::Client.new(client, options[:port])
                    rescue Exception => e
                        connection_failed(e, client, options)
                        return false
                    end
                end

                @client = client
                client.add_listener do |data|
                    plan_rebuilder.clear_integrated
                    plan_rebuilder.process_one_cycle(data)
                    time = push_cycle
                    on_live_update&.call(time)

                    cycle = plan_rebuilder.cycle_index
                    time = plan_rebuilder.cycle_start_time
                    on_info&.call("@#{cycle} - #{time.strftime('%H:%M:%S.%3N')}")
                end
                @connection_pull = GLib::Timeout.add(Integer(options[:update_period] * 1000)) do
                    error = nil
                    begin
                        client.read_and_process_pending(max: 0.1)
                    rescue Exception => e
                        error = e
                    end
                    if error
                        disconnect
                        on_warn&.call("Disconnected: #{error.message}")
                        puts error.message
                        puts "  #{error.backtrace.join("\n  ")}"
                        connect(hostname, options) if hostname
                        false
                    else
                        true
                    end
                end
                true
            end

            def disconnect
                @client&.disconnect
                if @connection_pull
                    GLib::Source.remove(@connection_pull)
                    @connection_pull = nil
                end
            end

            def cycle_start_time
                plan_rebuilder.cycle_start_time
            end

            # The start time of the first received cycle
            def start_time
                plan_rebuilder.start_time
            end

            # The end time of the last received cycle
            def current_time
                plan_rebuilder.current_time
            end

            # The time of the currently selected snapshot
            def display_time
                @display_time || start_time
            end

            private

            # Append a row while alternating the row background color
            def append_row(row)
                if @row_count.odd?
                    row.add_css_class("roby-cycle-row-alt")
                end
                @row_count += 1
                @list.append(row)
            end

            # Install the CSS rule used to alternate row colors.
            #
            # The provider is added at most once per display.
            def install_row_style
                return if self.class.row_style_installed?

                display = Gdk::Display.default
                return unless display

                provider = Gtk::CssProvider.new
                provider.load_from_string(<<~CSS)
                    .roby-cycle-row-alt {
                        background-color: alpha(@theme_fg_color, 0.08);
                    }
                CSS
                Gtk::StyleContext.add_provider_for_display(
                    display, provider, Gtk::StyleProvider::PRIORITY_APPLICATION
                )
                self.class.row_style_installed = true
            end

            def setup_context_menu
                click = Gtk::GestureClick.new
                click.set_button(3)
                click.signal_connect("pressed") do |_gesture, _n_press, x, y|
                    show_context_menu(x, y)
                end
                @list.add_controller(click)
            end

            def show_context_menu(x, y)
                row = @list.get_row_at_y(y.to_i)
                return unless row

                cycle_index = row.instance_variable_get(:@roby_cycle)
                return unless cycle_index

                popover = Gtk::Popover.new
                box = Gtk::Box.new(:vertical, 2)
                button = Gtk::Button.new(label: "Step-by-step from there")
                button.signal_connect("clicked") do
                    popover.popdown
                    stepping = Stepping.new(
                        self,
                        current_plan,
                        logfile.dup,
                        cycle_index
                    )
                    stepping.exec
                end
                box.append(button)
                popover.set_child(box)
                popover.set_parent(@list)
                popover.set_pointing_to(Gdk::Rectangle.new(x.to_i, y.to_i, 1, 1))
                popover.signal_connect("closed") { popover.unparent }
                popover.popup
            end
        end
    end
end
