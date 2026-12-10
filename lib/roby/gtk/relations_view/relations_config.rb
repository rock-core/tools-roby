# frozen_string_literal: true

require "gtk4"
require "roby/gtk/application"
require "roby/gtk/geometry"

module Roby
    module GTK
        # Window that allows to configure a {RelationsCanvas}
        #
        # It offers:
        # * task label configuration (ownership, stripped prefixes)
        # * display policy selection
        # * the list of task relations, each with its display/layout state and
        #   color
        # * the graphviz layout method
        class RelationsConfig < Gtk::Window
            METHODS = ["Auto", "dot [rankdir=LR]", "dot [rankdir=TB]", "circo",
                       "neato [overlap=false]", "neato [overlap=false,mode=hier]",
                       "twopi", "fdp"].freeze

            attr_reader :display

            def initialize(display:, widget: nil)
                super()
                self.application = Roby::GTK.application if Roby::GTK.application
                @display = display

                unless system("dot", "-V")
                    raise "the 'dot' tool is unavailable"
                end

                set_title("RelationsConfig")
                set_default_size(428, 668)

                box = Gtk::Box.new(:vertical, 4)
                box.append(build_task_labels_frame)
                box.append(build_display_options_frame)
                box.append(build_relations_view)
                set_child(box)
            end

            private

            def build_task_labels_frame
                frame = Gtk::Frame.new
                frame.label = "Task Labels"

                grid = Gtk::Grid.new
                grid.set_column_spacing(4)
                grid.set_row_spacing(4)

                show_ownership = Gtk::CheckButton.new
                show_ownership.label = "Show ownership"
                show_ownership.active = display.show_ownership
                show_ownership.signal_connect("toggled") do |widget|
                    display.show_ownership = widget.active?
                    display.update
                end
                grid.attach(show_ownership, 0, 0, 1, 1)

                label = Gtk::Label.new("Remove the following prefixes (comma-separated)")
                label.set_wrap(true)
                label.set_xalign(0.0)
                grid.attach(label, 0, 1, 1, 1)

                removed_prefixes = Gtk::Entry.new
                removed_prefixes.text = display.removed_prefixes.to_a.join(",")
                removed_prefixes.signal_connect("changed") do |widget|
                    display.removed_prefixes = widget.text.split(",")
                    delayed_update
                end
                grid.attach(removed_prefixes, 0, 2, 1, 1)

                frame.set_child(grid)
                frame
            end

            def build_display_options_frame
                frame = Gtk::Frame.new
                frame.label = "Display Options"

                grid = Gtk::Grid.new
                grid.set_column_spacing(4)
                grid.set_row_spacing(4)

                explicit = Gtk::CheckButton.new
                explicit.label = "Explicit hide/show management"
                emitters = Gtk::CheckButton.new
                emitters.label = "Only show tasks that emit events"
                emitters.set_group(explicit)
                emitters_and_parents = Gtk::CheckButton.new
                emitters_and_parents.label = "Only show tasks that emit events and their parents"
                emitters_and_parents.set_group(explicit)
                case display.display_policy
                when :explicit
                    explicit.active = true
                when :emitters
                    emitters.active = true
                when :emitters_and_parents
                    emitters_and_parents.active = true
                end
                explicit.signal_connect("toggled") do |widget|
                    if widget.active?
                        display.display_policy = :explicit
                        delayed_update
                    end
                end
                emitters.signal_connect("toggled") do |widget|
                    if widget.active?
                        display.display_policy = :emitters
                        delayed_update
                    end
                end
                emitters_and_parents.signal_connect("toggled") do |widget|
                    if widget.active?
                        display.display_policy = :emitters_and_parents
                        delayed_update
                    end
                end
                grid.attach(explicit, 0, 0, 2, 1)
                grid.attach(emitters, 0, 1, 2, 1)
                grid.attach(emitters_and_parents, 0, 2, 2, 1)

                hidden_label = Gtk::Label.new("Hide tasks whose label matches (comma-separated)")
                hidden_label.set_wrap(true)
                hidden_label.set_xalign(0.0)
                grid.attach(hidden_label, 0, 3, 2, 1)
                hidden_labels = Gtk::Entry.new
                hidden_labels.text = display.hidden_labels.to_a.join(",")
                hidden_labels.signal_connect("changed") do |widget|
                    display.hidden_labels = widget.text.split(",")
                    delayed_update
                end
                grid.attach(hidden_labels, 0, 4, 2, 1)

                show_finalized = Gtk::CheckButton.new
                show_finalized.label = "Show finalized objects"
                show_finalized.active = !display.hide_finalized
                show_finalized.signal_connect("toggled") do |widget|
                    display.hide_finalized = !widget.active?
                    display.update
                end
                grid.attach(show_finalized, 0, 5, 2, 1)

                layout_label = Gtk::Label.new("Layout method")
                layout_label.set_xalign(0.0)
                grid.attach(layout_label, 0, 6, 1, 1)
                grid.attach(build_layout_method_combo, 1, 6, 1, 1)

                frame.set_child(grid)
                frame
            end

            def build_layout_method_combo
                combo = Gtk::ComboBoxText.new
                METHODS.each { |method| combo.append_text(method) }
                combo.active = 0
                combo.signal_connect("changed") do |widget|
                    index = widget.active
                    display.layout_method =
                        if index <= 0
                            nil
                        else
                            METHODS[index]
                        end
                    display.update
                end
                combo
            end

            def build_relations_view
                scrolled = Gtk::ScrolledWindow.new
                scrolled.set_policy(:automatic, :automatic)
                scrolled.set_vexpand(true)

                list = Gtk::ListBox.new
                list.set_selection_mode(:none)

                header = Gtk::Label.new
                header.set_markup("<b><i>Task structure</i></b>")
                header.set_xalign(0.0)
                header_row = Gtk::ListBoxRow.new
                header_row.set_activatable(false)
                header_row.set_child(header)
                list.append(header_row)

                Roby::TaskStructure.relations.to_a.each do |relation|
                    list.append(build_relation_row(relation))
                end

                scrolled.set_child(list)
                scrolled
            end

            def build_relation_row(relation)
                row_box = Gtk::Box.new(:horizontal, 6)

                show = Gtk::CheckButton.new
                show.label = "Show"
                show.active = display.relation_enabled?(relation)

                layout = Gtk::CheckButton.new
                layout.label = "Layout"
                layout.active = display.layout_relation?(relation) && !display.relation_enabled?(relation)

                show.signal_connect("toggled") do |widget|
                    if widget.active?
                        display.enable_relation(relation)
                        layout.active = true
                    elsif layout.active?
                        display.layout_relation(relation)
                    else
                        display.ignore_relation(relation)
                    end
                    display.update
                end
                layout.signal_connect("toggled") do |widget|
                    next if show.active?

                    if widget.active?
                        display.layout_relation(relation)
                    else
                        display.ignore_relation(relation)
                    end
                    display.update
                end

                name = Gtk::Label.new(relation.name.gsub(/.*Structure::/, ""))
                name.set_xalign(0.0)
                name.set_hexpand(true)

                color_button = Gtk::Button.new(label: display.relation_color(relation))
                color_button.signal_connect("clicked") do
                    if (color = choose_color(display.relation_color(relation)))
                        display.update_relation_color(relation, color)
                        color_button.label = color
                        display.update
                    end
                end

                row_box.append(show)
                row_box.append(layout)
                row_box.append(name)
                row_box.append(color_button)

                row = Gtk::ListBoxRow.new
                row.set_child(row_box)
                row
            end

            def choose_color(current)
                dialog = Gtk::ColorChooserDialog.new(title: "Relation Color", parent: self)
                begin
                    dialog.set_rgba(Gdk::RGBA.parse(current))
                rescue StandardError
                    # Ignore, the dialog will just start with its default color
                end
                dialog.add_button("Cancel", :cancel)
                dialog.add_button("Select", :accept)
                return unless Roby::GTK.run_modal(dialog) == Gtk::ResponseType::ACCEPT

                rgba = dialog.get_rgba
                format("#%02x%02x%02x",
                       (rgba.red * 255).round,
                       (rgba.green * 255).round,
                       (rgba.blue * 255).round)
            end

            # The amount of time we wait before triggering an update on the display.
            # This is meant to avoid unnecessary updates (for instance for
            # configuration parameters in textboxes)
            DELAYED_UPDATE_TIMEOUT = 500

            def delayed_update
                if @delayed_update_source
                    GLib::Source.remove(@delayed_update_source)
                end
                @delayed_update_source = GLib::Timeout.add(DELAYED_UPDATE_TIMEOUT) do
                    @delayed_update_source = nil
                    display.update
                    false
                end
            end
        end
    end
end
