# frozen_string_literal: true

require "gtk4"
require "cgi"
require "roby/gtk/application"
require "roby/gtk/plan_rebuilder_widget"
require "roby/gtk/relations_view"
require "roby/gtk/chronicle_view"

module Roby
    module GTK
        # Main UI for log display
        class LogDisplay < Gtk::Window
            # The PlanRebuilder object that gets the data
            attr_reader :plan_rebuilder
            # The history widget
            attr_reader :history_widget
            # The set of displays that have been created so far
            #
            # It is managed as a mapping from the view class name to an array of
            # views. The array can contain nil elements. This is used to restore
            # configurations across software restarts (i.e. the index is used as
            # an ID for the widget)
            attr_reader :displays
            # The Gtk::MenuButton that allows to create new displays
            attr_reader :btn_create_display
            # The label widget that is used to display information/warning
            # messages
            attr_reader :lbl_info

            class << self
                # Registered plan displays
                #
                # It is a mapping from the displayed name (shown to the users)
                # to the name of the underlying class
                attr_reader :available_displays
            end
            @available_displays =
                { "Relations" => "Roby::GTK::RelationsView",
                  "Chronicle" => "Roby::GTK::ChronicleView" }

            def initialize(_parent = nil, plan_rebuilder = nil)
                super()
                self.application = Roby::GTK.application if Roby::GTK.application

                plan_rebuilder ||= DRoby::PlanRebuilder.new
                @plan_rebuilder = plan_rebuilder

                @displays = Hash.new { |h, k| h[k] = [] }

                @btn_create_display = Gtk::MenuButton.new
                @btn_create_display.label = "New Display"
                @btn_create_display.set_popover(build_create_display_popover)

                @lbl_info = Gtk::Label.new
                @lbl_info.set_xalign(0.0)
                @history_widget = PlanRebuilderWidget.new(self, plan_rebuilder)
                @history_widget.on_info = ->(message) { info(message) }
                @history_widget.on_warn = ->(message) { warn(message) }
                @history_widget.on_source_changed = lambda {
                    updateWindowTitle
                    each_display(&:updateWindowTitle)
                }
                @history_widget.on_applied_snapshot = lambda { |time|
                    each_display do |view|
                        view.setDisplayTime(time) if view.respond_to?(:setDisplayTime)
                    end
                }
                @history_widget.on_live_update = lambda { |time|
                    each_display do |view|
                        view.setCurrentTime(time) if view.respond_to?(:setCurrentTime)
                    end
                }
                @history_widget.on_added_snapshot = lambda { |cycle|
                    each_display do |view|
                        view.addedSnapshot(cycle) if view.respond_to?(:addedSnapshot)
                    end
                }

                box = Gtk::Box.new(:vertical, 4)
                box.append(@btn_create_display)
                box.append(@lbl_info)
                box.append(@history_widget)
                set_child(box)

                set_default_size(300, 500)
                updateWindowTitle
            end

            def updateWindowTitle
                self.title = history_widget.window_title || "roby-display"
            end

            def create_all_displays
                self.class.available_displays.each do |(_, klass_name)|
                    create_display(klass_name)
                end
            end

            def allocate_id(klass_name)
                displays[klass_name].size
            end

            def display_from_id(klass_name, id)
                displays[klass_name][id]
            end

            def create_display(name, id = nil)
                # Check whether +name+ is not a user-visible string
                self.class.available_displays.each do |user_name, klass_name|
                    if user_name.downcase == name.downcase
                        name = klass_name
                        break
                    end
                end

                id ||= allocate_id(name)
                if displays[name][id]
                    raise ArgumentError, "there is already a view of type #{name} with ID #{id}"
                end

                klass = begin Object.const_get(name)
                rescue NameError => e
                    Roby.warn "cannot create display of class #{name}: #{e}"
                    return
                end

                view = klass.new(@history_widget)
                view.application = Roby::GTK.application if Roby::GTK.application
                if view.respond_to?(:live=)
                    view.live = false
                end
                if history_widget.start_time && history_widget.current_time
                    view.update_time_range(history_widget.start_time, history_widget.current_time)
                    view.update_display_time(history_widget.display_time)
                end
                view.signal_connect("close-request") do
                    remove_display(name, id)
                    false
                end

                view.present
                displays[name][id] = view
                view
            end

            def remove_display(name, id)
                view = displays[name][id]
                displays[name][id] = nil
                view
            end

            def info(message)
                lbl_info.text = message
            end

            def warn(message)
                lbl_info.set_markup("<span foreground=\"red\">#{CGI.escapeHTML(message)}</span>")
            end

            # Opens +filename+ and reads the data from there
            def open(filename, index_path: nil)
                history_widget.open(filename, index_path: index_path)
            end

            # Displays the data incoming from +client+
            #
            # +client+ is assumed to be a {DRoby::Logfile::Client} instance
            def connect(client, options = {})
                history_widget.connect(client, options)
            end

            # Creates a new display that will display the information
            # present in +filename+
            def self.from_file(filename, plan_rebuilder = nil)
                view = new(nil, plan_rebuilder)
                view.open(filename)
                view
            end

            def load_options(path)
                if (new_options = YAML.load(File.read(path)))
                    apply_options(new_options)
                end
            end

            def save_options
                options = {}
                options["main"] = {}
                options["plugins"] = Roby.app.plugins.map(&:first)
                save_widget_state(options["main"], self)
                options["views"] = []
                displays.each do |(_, views)|
                    views.each_with_index do |view, id|
                        next unless view

                        view_options = {}
                        view_options["class"] = view.class.name
                        view_options["id"] = id
                        save_widget_state(view_options, view)

                        if view.respond_to?(:save_options)
                            view_options.merge!(view.save_options)
                        end
                        options["views"] << view_options
                    end
                end
                options
            end

            def save_widget_state(options, widget)
                options["geometry"] =
                    [0, 0, widget_size(widget, :width), widget_size(widget, :height)]
            end

            def widget_size(widget, dimension)
                size = widget.public_send(dimension)
                if size > 0
                    size
                else
                    (dimension == :width ? 300 : 500)
                end
            rescue StandardError
                dimension == :width ? 300 : 500
            end

            def apply_widget_state(options, widget)
                if (geom = options["geometry"])
                    widget.set_default_size(geom[2], geom[3])
                end
            end

            def apply_options(options)
                (options["plugins"] || []).each do |plugin_name|
                    begin
                        Roby.app.using plugin_name
                    rescue ArgumentError => e
                        Roby.warn "the display configuration file mentions the "\
                                  "#{plugin_name} plugin, but it is not available "\
                                  "on this system. Some information might not "\
                                  "be displayed"
                    end
                end

                apply_widget_state(options["main"] || {}, self)
                (options["views"] || []).each do |view_options|
                    id = view_options["id"]
                    klass_name = view_options["class"]
                    if (w = display_from_id(klass_name, id))
                        if w.class.name != klass_name
                            next
                        end
                    elsif !(w = create_display(klass_name, id))
                        next
                    end

                    apply_widget_state(view_options, w)
                    if w.respond_to?(:apply_options)
                        w.apply_options(view_options)
                    end
                end
            end

            private

            def each_display
                displays.each_value do |views|
                    views.each do |view|
                        yield(view) if view
                    end
                end
            end

            def build_create_display_popover
                popover = Gtk::Popover.new
                box = Gtk::Box.new(:vertical, 2)
                self.class.available_displays.each do |name, klass_name|
                    button = Gtk::Button.new(label: name)
                    button.signal_connect("clicked") do
                        popover.popdown
                        create_display(klass_name)
                    end
                    box.append(button)
                end
                popover.set_child(box)
                popover
            end
        end
    end
end
