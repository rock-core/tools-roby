# frozen_string_literal: true

require "gtk4"
require "cgi"
require "roby/gtk/application"

module Roby
    module GTK
        # Widget that can be used to display the information about a plan object
        # (either relation or task)
        #
        # The object should be provided to #display to update the view.
        # #activate can then be used to show the widget and make it toplevel
        # (force its visibility).
        class ObjectInfoView < Gtk::Window
            # Called with a Time object when the user activates a time field
            attr_accessor :on_selected_time

            def initialize(_parent = nil)
                super()
                self.application = Roby::GTK.application if Roby::GTK.application
                set_default_size(400, 400)

                @list = Gtk::ListBox.new
                @list.set_selection_mode(:single)
                @rows = []
                @list.signal_connect("row-activated") do |_listbox, row|
                    time = row.instance_variable_get(:@roby_time)
                    on_selected_time&.call(time) if time
                end

                scrolled = Gtk::ScrolledWindow.new
                scrolled.set_policy(:automatic, :automatic)
                scrolled.set_child(@list)
                set_child(scrolled)
            end

            # Updates the view to display the information about +obj+
            def display(obj, plan = nil)
                sections = []
                if obj.kind_of?(Array)
                    from, to, rel = obj
                    section = [
                        rel.to_s,
                        ["from: #{from}",
                         "to: #{to}",
                         "info: #{plan.task_relation_graph_for(rel).edge_info(from, to)}"]
                    ]
                    sections << section

                elsif obj.kind_of?(Task)
                    sections << ["Model", [obj.model.name]]
                    # Add general task information (owner, arguments, ...)
                    text = obj.arguments.map do |key, value|
                        "#{key}: #{value}"
                    end
                    sections << ["Arguments", text]

                    # Add the history
                    if obj.failed_to_start?
                        text = []
                        text << ["Failed to start at #{Roby.format_time(obj.failed_to_start_time)}", obj.failed_to_start_time]
                        text.concat(Roby.format_exception(obj))
                    else
                        text = obj.history.map do |event|
                            time_as_text = Roby.format_time(event.time).to_s
                            ["#{time_as_text}: #{event.symbol}", event.time]
                        end
                    end
                    sections << ["History", text]
                    sections << ["Model Ancestry", obj.model.ancestors.map(&:name)]
                else
                    return false
                end

                self.title = "Details for #{obj}"
                clear
                sections.each do |header, lines|
                    add_row(header, header: true) if header
                    lines.each do |txt, time|
                        add_row("  #{txt}", time: time)
                    end
                end
                true
            end

            # Shows the widget and makes it visible (i.e. toplevel)
            def activate
                present
            end

            private

            def clear
                @rows.each { |row| @list.remove(row) }
                @rows.clear
            end

            def add_row(text, header: false, time: nil)
                label = Gtk::Label.new
                label.set_xalign(0.0)
                label.set_halign(:start)
                if header
                    label.set_markup("<b>#{CGI.escapeHTML(text.to_s)}</b>")
                else
                    label.text = text.to_s
                end
                row = Gtk::ListBoxRow.new
                row.set_child(label)
                row.instance_variable_set(:@roby_time, time)
                @list.append(row)
                @rows << row
                row
            end
        end
    end
end
