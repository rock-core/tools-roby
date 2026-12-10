# frozen_string_literal: true

require "gtk4"
require "cairo"
require "roby/gtk/application"
require "roby/gtk/canvas_view"
require "roby/gtk/relations_view/relations_canvas"
require "roby/gtk/relations_view/relations_config"
require "roby/gtk/scheduler_view"
require "roby/gtk/object_info_view"

module Roby
    module GTK
        # Plan display that shows a snapshot of the event/task structure, as
        # well as the events emitted within the last cycle
        class RelationsView < Gtk::Window
            attr_reader :view, :scheduler_view, :history_widget, :canvas_view

            ZOOM_STEP = 1.25

            def initialize(history_widget, _parent = nil)
                super()
                self.application = Roby::GTK.application if Roby::GTK.application
                @history_widget = history_widget

                @view = RelationsCanvas.new([history_widget.current_plan])
                @canvas_view = CanvasView.new
                @canvas_view.scene = view.scene
                @view.view = @canvas_view
                @canvas_view.on_double_click = ->(item) { display_object_info(item) }
                @canvas_view.on_right_click = ->(item, x, y) { display_context_menu(item, x, y) }

                @scheduler_view = SchedulerView.new
                scheduler_holder = Gtk::Box.new(:vertical, 0)
                scheduler_holder.append(scheduler_view)
                scheduler_holder.set_size_request(-1, 100)

                paned = Gtk::Paned.new(:vertical)
                paned.set_start_child(build_canvas_holder)
                paned.set_end_child(scheduler_holder)
                paned.set_position(400)
                paned.set_resize_start_child(true)
                paned.set_shrink_start_child(false)

                box = Gtk::Box.new(:vertical, 0)
                box.append(build_menu_bar)
                box.append(paned)
                set_child(box)

                set_default_size(948, 683)
                updateWindowTitle
            end

            def window_title
                title
            end

            def window_title=(value)
                self.title = value
            end

            # Slot used to make the widget update its title when e.g. the
            # underlying history widget changed its source
            def updateWindowTitle
                self.window_title =
                    if (parent_title = history_widget.window_title)
                        "#{parent_title}: Relations"
                    else
                        "roby-display: Relations"
                    end
            end

            def setDisplayTime(time)
                scheduler_view.display(history_widget.current_plan.consolidated_scheduler_state)
                view.update(time)
            end

            def setCurrentTime(time)
                view.update(time)
            end

            def update_time_range(start_time, current_time); end

            def update_display_time(time)
                scheduler_view.display(history_widget.current_plan.consolidated_scheduler_state)
                view.update(time)
            end

            def save_options
                view.save_options
            end

            def apply_options(options)
                view.apply_options(options)
            end

            private

            # Wrap the canvas in scrollbars so that a graph larger than the
            # window can be navigated
            def build_canvas_holder
                holder = Gtk::Grid.new
                holder.attach(@canvas_view, 0, 0, 1, 1)
                holder.attach(
                    Gtk::Scrollbar.new(:vertical, @canvas_view.vertical_adjustment),
                    1, 0, 1, 1
                )
                holder.attach(
                    Gtk::Scrollbar.new(:horizontal, @canvas_view.horizontal_adjustment),
                    0, 1, 1, 1
                )
                holder
            end

            def build_menu_bar
                bar = Gtk::Box.new(:horizontal, 4)
                bar.append(build_menu_button)

                keep_signals = Gtk::CheckButton.new
                keep_signals.label = "Keep Signals"
                keep_signals.active = view.keep_signals || false
                keep_signals.signal_connect("toggled") do |widget|
                    view.keep_signals = widget.active?
                end
                bar.append(keep_signals)
                bar
            end

            def build_menu_button
                button = Gtk::MenuButton.new
                button.label = "View"

                popover = Gtk::Popover.new
                box = Gtk::Box.new(:vertical, 2)
                add_menu_item(box, "Show All") { show_all }
                add_menu_item(box, "Zoom +") { canvas_view.zoom_by(ZOOM_STEP) }
                add_menu_item(box, "Zoom -") { canvas_view.zoom_by(1.0 / ZOOM_STEP) }
                add_menu_item(box, "Fit View") do
                    canvas_view.fit_in_view(canvas_view.scene.items_bounding_rect)
                end
                add_menu_item(box, "SVG Export") { export_svg }
                add_menu_item(box, "Print (PDF)") { print_pdf }
                add_menu_item(box, "Configure") { open_configuration }

                popover.set_child(box)
                button.set_popover(popover)
                button
            end

            def add_menu_item(box, label, &block)
                button = Gtk::Button.new(label: label)
                button.signal_connect("clicked", &block)
                box.append(button)
                button
            end

            def show_all
                # NOTE: do not use each_key here as set_visibility modifies graphics
                view.graphics.keys.each do |obj|
                    if obj.kind_of?(Roby::Task::DRoby) ||
                       (obj.kind_of?(Roby::EventGenerator::DRoby) && !obj.respond_to?(:task))
                        view.set_visibility(obj, true)
                    end
                end
                view.update
            end

            def open_configuration
                @configuration_widget ||= RelationsConfig.new(display: view)
                @configuration_widget.present
            end

            def display_object_info(item)
                return unless item

                obj = view.object_of(item) || view.relation_of(item)
                return unless obj

                @object_info ||= ObjectInfoView.new
                if @object_info.display(obj, view.plans[0])
                    @object_info.present
                end
            end

            def display_context_menu(item, x, y)
                return if item && !(obj = view.object_of(item))
                return unless obj.kind_of?(Roby::Task)

                popover = Gtk::Popover.new
                box = Gtk::Box.new(:vertical, 2)
                add_menu_item(box, "Hide") do
                    view.selected_objects.delete(obj)
                    view.update
                    popover.popdown
                end
                add_menu_item(box, "Hide children") do
                    obj.plan.compute_useful_tasks([obj]).each do |child|
                        view.selected_objects.delete(child) unless child == obj
                    end
                    view.update
                    popover.popdown
                end
                add_menu_item(box, "Show children") do
                    obj.plan.compute_useful_tasks([obj]).each do |child|
                        view.selected_objects << child unless child == obj
                    end
                    view.update
                    popover.popdown
                end
                popover.set_child(box)
                popover.set_parent(canvas_view)
                popover.set_pointing_to(Gdk::Rectangle.new(x.to_i, y.to_i, 1, 1))
                popover.signal_connect("closed") { popover.unparent }
                popover.popup
            end

            def export_svg
                path = ask_save_path("SVG Export")
                return unless path

                bbox = view.scene.items_bounding_rect
                width = [bbox.width.to_i, 1].max
                height = [bbox.height.to_i, 1].max
                surface = Cairo::SVGSurface.new(path, width, height)
                render_scene_to(surface, bbox)
                surface.finish
            end

            def print_pdf
                path = ask_save_path("Print to PDF")
                return unless path

                bbox = view.scene.items_bounding_rect
                width = [bbox.width.to_i, 1].max
                height = [bbox.height.to_i, 1].max
                surface = Cairo::PDFSurface.new(path, width, height)
                render_scene_to(surface, bbox)
                surface.finish
            end

            def render_scene_to(surface, bbox)
                cr = Cairo::Context.new(surface)
                cr.set_source_rgb(1, 1, 1)
                cr.paint
                cr.translate(-bbox.x, -bbox.y)
                view.scene.draw(cr)
            end

            def ask_save_path(title)
                dialog = Gtk::FileChooserDialog.new(
                    title: title,
                    parent: self,
                    action: Gtk::FileChooserAction::SAVE,
                    buttons: [["Cancel", :cancel], ["Save", :accept]]
                )
                response = Roby::GTK.run_modal(dialog)
                return unless response == Gtk::ResponseType::ACCEPT

                file = dialog.file
                file&.path
            end
        end
    end
end
