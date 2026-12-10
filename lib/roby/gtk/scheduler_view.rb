# frozen_string_literal: true

require "gtk4"
require "erb"
require "cgi"

module Roby
    module GTK
        # View for scheduling-related log events
        class SchedulerView < Gtk::ScrolledWindow
            def initialize
                super()
                set_policy(:automatic, :automatic)

                @label = Gtk::Label.new
                @label.set_wrap(true)
                @label.set_xalign(0.0)
                @label.set_yalign(0.0)
                @label.set_selectable(true)
                @label.set_use_markup(true)
                set_child(@label)

                set_vexpand(true)
            end

            def resources_dir
                File.expand_path(__dir__)
            end

            def scheduler_view_rhtml
                File.join(resources_dir, "scheduler_view.html.erb")
            end

            def erb
                unless @erb
                    template = File.read(scheduler_view_rhtml)
                    @erb = ERB.new(template)
                end
                @erb
            end

            def format_pp(object)
                object_s = CGI.escapeHTML(PP.pp(object, +""))
                "<pre>#{object_s}</pre>"
            end

            def format_msg_string(msg, *args)
                string = args.each_with_index.inject(msg) do |updated_msg, (a, i)|
                    a = if a.respond_to?(:map)
                            a.map(&:to_s).join(", ")
                        else
                            a.to_s
                        end
                    updated_msg.gsub "%#{i + 1}", a
                end
                CGI.escapeHTML(string)
            end

            # Displays the state of the scheduler. It clears existing
            # information
            #
            # @param [Schedulers::State] state the state
            def display(state)
                code = erb.result(binding)
                return if @code == code

                scroll_position = vadjustment.value
                @code = code
                @label.set_markup(html_to_markup(code))
                GLib::Idle.add do
                    vadjustment.value = scroll_position
                    false
                end
            end

            def contents_height
                @label.height
            end

            private

            # Convert the (very small) HTML subset produced by the ERB
            # template into Pango markup, which Gtk::Label understands.
            def html_to_markup(html)
                result = html.dup
                result.gsub!(/<div[^>]*>/, "")
                result.gsub!(%r{</div>}, "\n")
                result.gsub!(/<ul[^>]*>/, "\n")
                result.gsub!(%r{</ul>}, "\n")
                result.gsub!(/<li[^>]*>/, "  - ")
                result.gsub!(%r{</li>}, "\n")
                result.gsub!(/<pre[^>]*>/, "<tt>")
                result.gsub!(%r{</pre>}, "</tt>")
                result.gsub!(%r{<br\s*/?>}, "\n")
                result
            end
        end
    end
end
