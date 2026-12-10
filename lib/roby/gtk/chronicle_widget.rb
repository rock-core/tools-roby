# frozen_string_literal: true

require "set"
require "cairo"
require "gtk4"
require "utilrb/module/attr_predicate"
require "roby/gtk/application"
require "roby/gtk/geometry"
require "roby/gtk/text_metrics"
require "roby/gtk/styles"
require "roby/gtk/object_info_view"
require "roby/gtk/task_state_at"

module Roby
    module GTK
        # Widget to display tasks on a chronicle (i.e. timelines)
        #
        # Use {ChronicleView} when using a {PlanRebuilderWidget}
        #
        # The following interactions are available:
        #
        #   * CTRL + wheel: change time scale
        #   * wheel: vertical scroll
        #   * double-click: task info view
        class ChronicleWidget < Gtk::Grid
            # Font size, in points, used to render the chronicle
            FONT_SIZE = 12

            # Number of task lines to scroll per mouse wheel notch
            WHEEL_SCROLL_LINES = 3
            # Number of pixels to scroll per mouse wheel notch when scrolling
            # horizontally in time
            WHEEL_SCROLL_PIXELS = 50

            # Whether the widget gets live data in real time
            attr_predicate :live?
            def live=(flag)
                @live = flag
                self.track_current_time = live? && at_end?
            end
            # Whether the widget is currently tracking {#current_time}
            attr_predicate :track_current_time?, true
            # True if the time scroll bar is currently pressed
            attr_predicate :horizontal_scroll_bar_down?, true
            # Internal representation of the desired time scale. Don't use it
            # directly, but use #time_to_pixel or #pixel_to_time
            attr_reader :time_scale

            # Called with a Time when the user selects a time field
            attr_accessor :on_selected_time

            # Change the time scale and update the view
            def time_scale=(new_value)
                @time_scale = new_value
                @pixel_to_time =
                    if new_value < 0
                        new_value.abs
                    else
                        1.0 / new_value
                    end

                @time_to_pixel =
                    if new_value > 0
                        new_value
                    else
                        1.0 / new_value.abs
                    end

                update_scroll_ranges
                invalidate_layout_cache
                invalidate_current_tasks
                queue_draw
            end

            # Scale factor to convert seconds to pixels
            attr_reader :time_to_pixel
            # Scale factor to convert pixels to seconds
            attr_reader :pixel_to_time

            # How many pixels should there be between the 'now' line and the
            # right side, in pixels
            attr_reader :live_update_margin
            # The point (in pixels) where the current display time should be
            # located on the display
            attr_accessor :display_point
            # The time that is currently at the middle of the view
            attr_accessor :display_time
            # The system's current time
            attr_accessor :current_time
            # The startup time
            attr_accessor :base_time
            # The base height of a task line
            attr_accessor :task_height
            # The separation, in pixels, between tasks
            attr_accessor :task_separation
            # The index of the task that is currently at the top of the view
            attr_accessor :start_line
            # All known tasks
            attr_accessor :all_tasks
            # Job information about all known tasks
            attr_accessor :all_job_info
            # Scheduler information
            attr_reader :scheduler_state
            # The task layout as computed in the last call to #paint
            attr_reader :task_layout
            # The set of tasks that should currently be managed by the view
            attr_reader :current_tasks
            # An ordered set of [y, task]
            attr_reader :position_to_task
            # The current sorting mode
            attr_reader :sort_mode

            def sort_mode=(mode)
                unless %i[start_time last_event].include?(mode)
                    raise ArgumentError, "sort_mode can either be :start_time or :last_event, got #{mode}"
                end

                @sort_mode = mode
            end

            def reverse_sort?
                !!@reverse_sort
            end
            attr_writer :reverse_sort

            attr_reader :show_mode, :layout_cache, :messages_per_task, :filter, :filter_out, :horizontal_adjustment, :vertical_adjustment, :displayed_time_range

            def invalidate_layout_cache
                layout_cache.clear
            end

            def show_mode=(mode)
                unless %i[all running current in_range].include?(mode)
                    raise ArgumentError, "show_mode can be :all, :running, :in_range or :current, got #{mode}"
                end

                @show_mode = mode
            end

            # @return [Boolean] true if only the action's toplevel tasks are
            #   shown
            attr_predicate :restrict_to_jobs?

            def restrict_to_jobs=(set)
                @restrict_to_jobs = set
                setDisplayTime
                queue_draw
            end

            def filter=(value)
                @filter = value
                setDisplayTime
                queue_draw
            end

            def filter_out=(value)
                @filter_out = value
                setDisplayTime
                queue_draw
            end

            attr_predicate :show_future_events?, true

            def initialize
                super()
                @layout_cache = {}
                @messages_per_task = Hash.new { |h, k| h[k] = [] }
                @current_tasks = []
                @current_tasks_dirty = true
                self.time_scale = 10
                @task_height = 10
                @task_separation = 10
                @live_update_margin = 10
                @start_line = 0
                @all_tasks = Set.new
                @all_job_info = {}
                @scheduler_state = Schedulers::State.new
                @task_layout = []
                @paint_layouts = []
                @sort_mode = :start_time
                @reverse_sort = false
                @show_mode = :all
                @show_future_events = true
                @live = true
                @track_current_time = true
                @horizontal_scroll_bar_down = false
                @viewport_width = 500
                @viewport_height = 300
                @display_point = @viewport_width - @live_update_margin

                build_ui
            end

            # In GTK4, queueing a draw on a container does not re-run its
            # child's draw function (the child's render node stays cached).
            # Forward to the drawing area, otherwise state changes (scrolling,
            # zooming, filtering, ...) update the widget but never repaint it.
            def queue_draw
                @drawing_area&.queue_draw
                super
            end

            def clear_tasks_info
                all_tasks.clear
                all_job_info.clear
                self.scheduler_state = Schedulers::State.new
            end

            def scheduler_state=(state)
                messages_per_task.clear

                state.pending_non_executable_tasks.each do |msg, *args|
                    formatted_msg = Schedulers::State.format_message_into_string(msg, *args)
                    args.each do |obj|
                        if obj.kind_of?(Roby::Task)
                            messages_per_task[obj] << formatted_msg
                        end
                    end
                end

                scheduler_state.non_scheduled_tasks.each do |task, messages|
                    messages_per_task[task].concat(messages.map { |msg, *args| Schedulers::State.format_message_into_string(msg, task, *args) })
                end
                scheduler_state.actions.each do |task, messages|
                    messages_per_task[task].concat(messages.map { |msg, *args| Schedulers::State.format_message_into_string(msg, task, *args) })
                end
                @scheduler_state = state
            end

            # Add information to the chronicle for the next display update
            def add_tasks_info(tasks, job_info)
                tasks.each do |t|
                    if base_time && t.addition_time < base_time
                        update_base_time(t.addition_time)
                    end
                end

                all_tasks.merge(tasks)
                all_job_info.merge!(job_info)
            end

            def remove_tasks(tasks)
                tasks.each do |t|
                    all_tasks.delete(t)
                    all_job_info.delete(t)
                end
            end

            def contents_height
                update_current_tasks

                display_start, display_end = displayed_time_range
                fm = CanvasFontMetrics.new(FONT_SIZE)
                height = current_tasks.inject(0) do |h, t|
                    h + lay_out_task(fm, t).height(display_start, display_end)
                end
                height + current_tasks.size * task_separation + timeline_height
            end

            def update_time_range(start_time, current_time)
                update_base_time(start_time) if start_time
                update_current_time(current_time) if current_time
            end

            def update_base_time(time)
                @base_time = time
                invalidate_current_tasks
                invalidate_layout_cache
            end

            def update_current_time(time)
                @current_time = time
                unless base_time
                    update_base_time(time)
                end
                if !display_time || track_current_time?
                    update_display_time(time)
                else
                    update_scroll_ranges
                    invalidate_current_tasks
                end
            end

            def update_display_time(time)
                @display_time = time
                unless base_time
                    update_base_time(time)
                end

                update_display_point

                unless horizontal_scroll_bar_down?
                    update_scroll_ranges
                    sync_scroll do
                        horizontal_adjustment.value = time_to_pixel * (display_time - base_time)
                    end
                end

                invalidate_current_tasks
                queue_draw
            end

            def update_display_point
                display_point = @viewport_width - live_update_margin -
                                (current_time - display_time) * time_to_pixel
                display_point_min = @viewport_width / 2
                if display_point < display_point_min
                    display_point = display_point_min
                end
                @display_point = Integer(display_point)
                update_displayed_time_range
                invalidate_current_tasks
            end

            def update_displayed_time_range
                return unless display_time

                display_point = self.display_point
                window_width  = @viewport_width
                start_time = display_time - display_point * pixel_to_time
                end_time   = start_time + window_width * pixel_to_time
                @displayed_time_range = [start_time, end_time]
            end

            def invalidate_current_tasks
                @current_tasks_dirty = true
            end

            def current_tasks_dirty?
                @current_tasks_dirty
            end

            def update_current_tasks(force: false)
                return if !force && !current_tasks_dirty?

                current_tasks = all_tasks.dup
                if restrict_to_jobs?
                    current_tasks = all_job_info.keys.to_set
                end
                if filter
                    current_tasks = current_tasks.find_all { |t| t.to_s =~ filter }
                end
                if filter_out
                    current_tasks.delete_if { |t| t.to_s =~ filter_out }
                end
                started_tasks, pending_tasks = current_tasks.partition(&:start_time)

                if sort_mode == :last_event
                    not_yet_started, started_tasks = started_tasks.partition { |t| t.start_time > display_time }
                    current_tasks =
                        started_tasks.sort_by do |t|
                            last_event = nil
                            t.history.each do |ev|
                                if ev.time < display_time
                                    last_event = ev
                                else
                                    break
                                end
                            end
                            last_event.time
                        end
                    current_tasks = current_tasks.reverse
                    current_tasks.concat(not_yet_started.sort_by(&:start_time))
                    if show_mode == :all
                        current_tasks
                            .concat(pending_tasks.sort_by(&:addition_time))
                    end
                else
                    current_tasks =
                        (started_tasks + pending_tasks).sort_by { |t| t.start_time || t.addition_time }
                end

                start_time, end_time = displayed_time_range

                if start_time && (show_mode == :running || show_mode == :current)
                    current_tasks = current_tasks.find_all do |t|
                        (t.start_time && t.start_time < end_time) &&
                            (!t.end_time || t.end_time > start_time)
                    end

                    if show_mode == :current
                        current_tasks = current_tasks.find_all do |t|
                            t.history.any? { |ev| ev.time > start_time && ev.time < end_time }
                        end
                    end
                end

                tasks_in_range, tasks_outside_range =
                    current_tasks.partition do |t|
                        (t.addition_time <= end_time) &&
                            (!t.finalization_time || t.finalization_time >= start_time)
                    end

                if reverse_sort?
                    tasks_in_range = tasks_in_range.reverse
                    tasks_outside_range = tasks_outside_range.reverse
                end

                @current_tasks_dirty = false
                @current_tasks =
                    if show_mode == :in_range
                        tasks_in_range
                    else
                        tasks_in_range + tasks_outside_range
                    end
                update_vertical_range
            end

            def massage_slot_time_argument(time, default)
                time || default
            end

            def setDisplayTime(time = nil)
                time = massage_slot_time_argument(time, display_time)
                return unless time

                update_base_time(time) unless base_time
                update_current_time(time) unless current_time
                update_display_time(time)
                queue_draw
            end

            def setCurrentTime(time = nil)
                time = massage_slot_time_argument(time, current_time)
                return unless time

                update_base_time(time) unless base_time
                update_current_time(time)
                queue_draw
            end

            SCALES = [1, 2, 5, 10, 20, 30, 60, 90, 120, 300, 600, 1200, 1800, 3600].freeze

            def paint_timeline(cr, fm)
                text_height = fm.height

                # Display the current cycle time
                central_label = Roby.format_time(display_time)
                central_label_width = fm.width(central_label)
                central_time_max = display_point + central_label_width / 2
                if central_time_max + 3 > @viewport_width
                    central_time_max = @viewport_width - 3
                end
                central_time_min = central_time_max - central_label_width
                if central_time_min < 3
                    central_time_min = 3
                    central_time_max = central_time_min + central_label_width
                end
                pen = Pen.new(Color.new("gray"))
                draw_text(cr, central_time_min, text_height, central_label, pen)
                draw_rectangle_outline(cr, central_time_min - 2, 0,
                                       central_label_width + 4, text_height + 2, pen)

                # First, decide on the scale
                min_step_size = pixel_to_time * 1.5 * central_label_width
                step_size = SCALES.find do |scale|
                    scale > min_step_size
                end
                step_size ||= SCALES.last
                start_time, end_time = displayed_time_range
                black_pen = Pen.new(Color.new("black"))
                ruler_base_time = (start_time.to_f / step_size).floor * step_size
                ruler_base_x    = (ruler_base_time - start_time.to_f) * time_to_pixel
                step_count = ((end_time.to_f - ruler_base_time) / step_size).ceil
                step_count.times do |i|
                    time = step_size * i + ruler_base_time
                    pos  = step_size * i * time_to_pixel + ruler_base_x
                    time_as_text = Roby.format_time(Time.at(time))
                    time_as_text_width = fm.width(time_as_text)
                    min_x = pos - time_as_text_width / 2
                    max_x = pos + time_as_text_width / 2
                    if central_time_min > max_x || central_time_max < min_x
                        draw_text(cr, min_x, text_height, time_as_text, black_pen)
                    end
                    draw_line(cr, pos, text_height + fm.descent,
                              pos, text_height + fm.descent + TIMELINE_RULER_LINE_LENGTH,
                              black_pen)
                end
            end

            class TaskLayout
                attr_reader :base_time, :time_to_pixel, :fm, :task, :state, :add_point, :start_point, :end_point, :finalization_point, :event_height, :event_max_x, :events, :base_height
                attr_accessor :messages, :title, :top_y, :painted_height

                def initialize(task, base_time, time_to_pixel, fm)
                    @task = task
                    @base_time = base_time
                    @time_to_pixel = time_to_pixel
                    @fm = fm
                    @event_height = [2 * EVENT_CIRCLE_RADIUS, fm.height].max

                    @add_point = time_to_pixel * (task.addition_time - base_time)
                    @start_point = nil
                    @end_point   = nil
                    @finalization_point = nil

                    @state = :pending
                    @messages = []
                    @events = []
                    @event_max_x = []
                    @base_height = event_height
                    update
                end

                def update
                    return if @finalization_point

                    history_size = events.size
                    return if !task.finalization_time && task.history.size == history_size

                    last_event = task.last_event
                    if !last_event
                        @state = :pending
                    else
                        @state = GTK.task_state_at(task, last_event.time)
                        @time_last_event = last_event.time
                        end_time = last_event.time unless state != :running
                    end

                    if (start_time = task.start_time)
                        @time_first_event = start_time
                        @start_point = time_to_pixel * (start_time - base_time)
                    end
                    if end_time
                        @end_point = time_to_pixel * (end_time - base_time)
                    end
                    if (finalization_time = task.finalization_time)
                        @finalization_point = time_to_pixel * (finalization_time - base_time)
                    end

                    task.history[history_size..-1].each do |event|
                        append_event(event, event_height)
                    end
                end

                def append_event(event, event_height)
                    event_x = Integer(time_to_pixel * (event.time - base_time))
                    event_current_level = nil
                    event_max_x.each_with_index do |x, idx|
                        if x < event_x - EVENT_CIRCLE_RADIUS
                            event_current_level = idx
                            break
                        end
                    end
                    event_current_level ||= event_max_x.size

                    event_y = event_current_level * event_height
                    event_max_x[event_current_level] = event_x + 2 * EVENT_CIRCLE_RADIUS + fm.width(event.symbol.to_s)
                    events << [event.time, event_x, event_y, event.symbol.to_s]
                end

                def events_in_range(display_start_time, display_end_time)
                    if !@time_first_event
                        nil
                    elsif @time_first_event > display_end_time
                        nil
                    elsif @time_last_event < display_start_time
                        nil
                    else
                        result = []
                        events.each do |ev|
                            time = ev.first
                            if time > display_start_time
                                if time < display_end_time
                                    result << ev
                                else
                                    break
                                end
                            end
                        end
                        result unless result.empty?
                    end
                end

                def height(display_start_time, display_end_time)
                    if (events = events_in_range(display_start_time, display_end_time))
                        max_event_y = events.max_by { |_, _, y, _| y }
                        max_event_y = max_event_y[2]
                    end
                    (max_event_y || 0) + (messages.size + 1) * fm.height
                end
            end

            def lay_out_task(fm, task)
                layout = layout_cache[task] ||= TaskLayout.new(task, base_time, time_to_pixel, fm)
                layout.messages = messages_per_task.fetch(task, [])
                layout.update
                layout
            end

            def paint_tasks(cr, fm, top_y)
                current_point  = Integer((current_time - base_time) * time_to_pixel)
                display_offset = Integer(display_point - (display_time - base_time) * time_to_pixel)
                display_start_time, display_end_time = displayed_time_range
                view_height = @viewport_height

                text_height = fm.height
                text_ascent = fm.ascent
                text_descent = fm.descent

                update_current_tasks
                @paint_layouts = []
                current_tasks[start_line..-1]&.each do |task|
                    break if top_y > view_height

                    task_layout = lay_out_task(fm, task)
                    add_point, start_point, end_point, finalization_point =
                        task_layout.add_point, task_layout.start_point, task_layout.end_point, task_layout.finalization_point
                    state = task_layout.state
                    task = task_layout.task
                    event_height = task_layout.event_height

                    task_line_height = event_height
                    if (events = task_layout.events_in_range(display_start_time, display_end_time))
                        task_line_height += events.max_by { |_, _, y, _| y }[2]
                    end
                    if task_height > task_line_height
                        task_line_height = task_height
                    end

                    # Paint the pending stage, i.e. before the task started
                    top_task_line = top_y
                    draw_rectangle(cr, add_point + display_offset, top_task_line,
                                   (start_point || finalization_point || current_point) - add_point,
                                   task_line_height, TASK_BRUSHES[:pending], TASK_PENS[:pending])

                    if start_point
                        draw_rectangle(cr, start_point + display_offset, top_task_line,
                                       (end_point || current_point) - start_point,
                                       task_line_height, TASK_BRUSHES[:running], TASK_PENS[:running])

                        if state && state != :running
                            draw_rectangle(cr, (end_point || current_point) - 2 + display_offset, top_task_line,
                                           4, task_height, TASK_BRUSHES[state], TASK_PENS[state])
                        end
                    end

                    # Display the emitted events
                    event_baseline = top_task_line + event_height / 2
                    events&.each do |_, x, y, text|
                        x += display_offset
                        y += event_baseline
                        brush, pen = EVENT_STYLES[EVENT_CONTROLABLE | EVENT_EMITTED]
                        draw_ellipse(cr, x, y, EVENT_CIRCLE_RADIUS, brush, pen)
                        draw_text(cr, x + 2 * EVENT_CIRCLE_RADIUS, y, text, EVENT_NAME_PEN)
                    end

                    # Add the title
                    title_baseline = top_task_line + task_line_height + text_ascent
                    task_layout.title ||= task_timeline_title(task)
                    draw_text(cr, 0, title_baseline, task_layout.title, TASK_NAME_PEN)

                    # And finally display associated messages
                    messages_baseline = title_baseline + text_height
                    task_layout.messages.each do |msg|
                        messages_baseline += text_height
                        draw_text(cr, TASK_MESSAGE_MARGIN, messages_baseline, msg, TASK_MESSAGE_PEN)
                    end

                    task_layout.top_y = top_task_line
                    task_layout.painted_height = messages_baseline + text_descent - top_task_line
                    @paint_layouts << task_layout

                    top_y = messages_baseline + text_descent
                end
                @task_layout = @paint_layouts
            end

            def timeline_height
                fm = CanvasFontMetrics.new(FONT_SIZE)
                fm.height + fm.descent + TIMELINE_RULER_LINE_LENGTH
            end

            def paint(cr)
                return unless display_time

                fm = CanvasFontMetrics.new(FONT_SIZE)
                update_current_tasks
                paint_timeline(cr, fm)
                paint_tasks(cr, fm, timeline_height)

                # Draw the "zero" line
                draw_line(cr, display_point, fm.height + 2,
                          display_point, @viewport_height, Pen.new(Color.new("gray")))
            end

            def task_timeline_title(task)
                text = task.to_s
                return text unless (job_task = all_job_info[task])

                job_text = ["[#{job_task.job_id}]"]
                job_text << job_task.job_name

                if job_task.respond_to?(:action_model)
                    if job_task.action_model
                        job_text << job_task.action_model.name.to_s
                    end
                    arg_s = (job_task.action_arguments || {})
                            .map { |k, v| "#{k}: #{v}" }
                    job_text << "(#{arg_s.join(', ')})"
                    text = "#{job_text.join(' ')} / #{text}"
                end
                text
            end

            def clear
                all_tasks.clear
                all_job_info.clear
            end

            def update_scroll_ranges
                update_vertical_range
                line_max = current_tasks.empty? ? 0 : current_tasks.size - 1
                @start_line = [line_max, @start_line].compact.min
                return if horizontal_scroll_bar_down?

                if base_time && current_time && display_time
                    sync_scroll do
                        upper = [time_to_pixel * (current_time - base_time), 0].max
                        horizontal_adjustment.upper = upper
                        horizontal_adjustment.page_size = @viewport_width / 4.0
                        horizontal_adjustment.value = time_to_pixel * (display_time - base_time)
                    end
                end
            end

            private

            def at_end?
                maximum = horizontal_adjustment.upper - horizontal_adjustment.page_size
                horizontal_adjustment.value >= maximum - 1
            end

            def sync_scroll
                @syncing_scroll = true
                yield
            ensure
                @syncing_scroll = false
            end

            def build_ui
                @drawing_area = Gtk::DrawingArea.new
                @drawing_area.set_hexpand(true)
                @drawing_area.set_vexpand(true)
                @drawing_area.set_size_request(500, 280)
                @drawing_area.set_draw_func { |_area, cr| paint(cr) }
                @drawing_area.signal_connect("resize") do |_widget, width, height|
                    @viewport_width = width
                    @viewport_height = height
                    if track_current_time?
                        @display_point = width - live_update_margin
                    elsif display_time && current_time
                        update_display_point
                    end
                    update_displayed_time_range
                    invalidate_current_tasks
                end
                setup_mouse_handlers

                @horizontal_adjustment = Gtk::Adjustment.new(0, 0, 0, 1, 10, 0)
                @vertical_adjustment = Gtk::Adjustment.new(0, 0, 0, 1, 1, 0)

                @horizontal_scroll_bar =
                    Gtk::Scrollbar.new(:horizontal, @horizontal_adjustment)
                @vertical_scroll_bar =
                    Gtk::Scrollbar.new(:vertical, @vertical_adjustment)

                attach(@drawing_area, 0, 0, 1, 1)
                attach(@vertical_scroll_bar, 1, 0, 1, 1)
                attach(@horizontal_scroll_bar, 0, 1, 1, 1)
                set_hexpand(true)
                set_vexpand(true)

                @horizontal_adjustment.signal_connect("value-changed") do |adj|
                    next if @syncing_scroll

                    value = adj.value
                    self.track_current_time = live? && at_end?
                    if base_time
                        time = base_time + Float(value) * pixel_to_time
                        update_display_time(time)
                    end
                end
                @vertical_adjustment.signal_connect("value-changed") do |adj|
                    next if @syncing_scroll

                    value = adj.value.to_i
                    if value < current_tasks.size
                        self.start_line = value
                        queue_draw
                    end
                end

                setup_scroll_zoom
            end

            def setup_scroll_zoom
                scroll = Gtk::EventControllerScroll.new(:both_axes)
                scroll.signal_connect("scroll") do |controller, delta_x, delta_y|
                    event = controller.current_event
                    mods = event&.modifier_state
                    if mods && (mods & Gdk::ModifierType::CONTROL_MASK) != 0
                        handle_zoom_scroll(delta_y)
                    elsif (mods && (mods & Gdk::ModifierType::SHIFT_MASK) != 0) ||
                          (delta_y == 0 && delta_x != 0)
                        delta = delta_y != 0 ? delta_y : delta_x
                        @horizontal_adjustment.value +=
                            delta * WHEEL_SCROLL_PIXELS
                    else
                        @vertical_adjustment.value += delta_y * WHEEL_SCROLL_LINES
                    end
                    true
                end
                @drawing_area.add_controller(scroll)
            end

            # Change the time scale following a CTRL+wheel event
            def handle_zoom_scroll(delta_y)
                old = self.time_scale
                new = old - delta_y
                self.time_scale =
                    if new == 0
                        old > 0 ? -1 : 1
                    else
                        new
                    end
            end

            def setup_mouse_handlers
                click = Gtk::GestureClick.new
                click.set_button(1)
                click.signal_connect("pressed") do |_gesture, n_press, _x, y|
                    handle_double_click(y) if n_press == 2
                end
                @drawing_area.add_controller(click)
            end

            def handle_double_click(click_y)
                layout = @paint_layouts.find do |l|
                    l.top_y && click_y >= l.top_y &&
                        click_y <= (l.top_y + l.painted_height)
                end
                return unless layout

                @info_view ||= ObjectInfoView.new
                @info_view.on_selected_time = ->(time) { on_selected_time&.call(time) }
                if @info_view.display(layout.task)
                    @info_view.present
                end
            end

            def update_vertical_range
                return unless @vertical_adjustment

                sync_scroll do
                    @vertical_adjustment.upper = [current_tasks.size, 0].max
                    @vertical_adjustment.page_size = 1
                end
            end

            # --- Cairo drawing helpers -----------------------------------

            def apply_pen(cr, pen)
                pen.color.apply(cr)
                cr.set_line_width(pen.width || 1)
                cr.set_dash(pen.dot? ? [3, 3] : [])
            end

            def draw_rectangle(cr, x, y, width, height, brush, pen)
                cr.save
                cr.rectangle(x, y, width, height)
                if brush && brush.color
                    brush.color.apply(cr)
                    cr.fill_preserve
                end
                if pen && pen.color
                    apply_pen(cr, pen)
                    cr.stroke
                else
                    cr.new_path
                end
                cr.restore
            end

            def draw_rectangle_outline(cr, x, y, width, height, pen)
                cr.save
                cr.rectangle(x, y, width, height)
                apply_pen(cr, pen)
                cr.stroke
                cr.restore
            end

            def draw_ellipse(cr, center_x, center_y, radius, brush, pen)
                cr.save
                cr.translate(center_x, center_y)
                cr.arc(0, 0, radius, 0, 2 * Math::PI)
                if brush && brush.color
                    brush.color.apply(cr)
                    cr.fill_preserve
                end
                if pen && pen.color
                    apply_pen(cr, pen)
                    cr.stroke
                else
                    cr.new_path
                end
                cr.restore
            end

            def draw_text(cr, x, baseline, text, pen)
                cr.save
                cr.select_font_face("sans")
                cr.set_font_size(FONT_SIZE)
                pen.color.apply(cr)
                cr.move_to(x, baseline)
                cr.show_text(text.to_s)
                cr.restore
            end

            def draw_line(cr, x1, y1, x2, y2, pen)
                cr.save
                apply_pen(cr, pen)
                cr.move_to(x1, y1)
                cr.line_to(x2, y2)
                cr.stroke
                cr.restore
            end
        end
    end
end
