# frozen_string_literal: true

require "gtk4"
require "roby/gtk/geometry"

module Roby
    module GTK
        # A Gtk::DrawingArea that renders a {CanvasScene}
        #
        # It provides a subset of the QGraphicsView interface that the relation
        # view used: zooming, fitting a rectangle in view, and translating
        # mouse events to scene items.
        class CanvasView < Gtk::DrawingArea
            attr_reader :scene, :zoom
            # Adjustments that pan the view, for use with scrollbars
            attr_reader :horizontal_adjustment, :vertical_adjustment
            # Called as on_double_click.call(item) when a double-click happens
            attr_accessor :on_double_click
            # Called as on_right_click.call(item, x, y) on a right click
            attr_accessor :on_right_click

            # Extra margin, in pixels, kept around the scene when computing the
            # scrollable area
            SCROLL_PADDING = 20.0
            # Amount, in pixels, to scroll per mouse wheel notch
            WHEEL_SCROLL_STEP = 50.0

            def initialize
                super()
                @zoom = 1.0
                @pan_x = 0.0
                @pan_y = 0.0
                @needs_center = true
                @syncing_scroll = false
                @content_min_x = 0.0
                @content_min_y = 0.0
                set_hexpand(true)
                set_vexpand(true)
                set_size_request(250, 250)
                @view_width = 800
                @view_height = 600
                signal_connect("resize") do |_widget, width, height|
                    @view_width = width
                    @view_height = height
                    update_scroll_ranges
                end

                @horizontal_adjustment = Gtk::Adjustment.new(0, 0, 0, 1, 10, 0)
                @vertical_adjustment = Gtk::Adjustment.new(0, 0, 0, 1, 10, 0)
                @horizontal_adjustment.signal_connect("value-changed") do |adjustment|
                    scroll_to(adjustment.value, nil)
                end
                @vertical_adjustment.signal_connect("value-changed") do |adjustment|
                    scroll_to(nil, adjustment.value)
                end

                setup_draw
                setup_controllers
            end

            def scene=(scene)
                @scene = scene
                scene.view = self if scene.respond_to?(:view=)
                @needs_center = true
                queue_draw
            end

            def zoom=(value)
                @zoom = [[value, 0.05].max, 50.0].min
                queue_draw
            end

            # Multiply the current zoom factor, keeping the widget center fixed
            def zoom_by(factor)
                width = [allocated_width, 1].max
                height = [allocated_height, 1].max
                center_scene_x = (width / 2.0 - @pan_x) / @zoom
                center_scene_y = (height / 2.0 - @pan_y) / @zoom
                self.zoom = @zoom * factor
                @pan_x = width / 2.0 - center_scene_x * @zoom
                @pan_y = height / 2.0 - center_scene_y * @zoom
                queue_draw
            end

            def reset_matrix
                @zoom = 1.0
                @needs_center = true
                queue_draw
            end
            alias resetMatrix reset_matrix

            # Fit +rect+ (a RectF in scene coordinates) in the view
            def fit_in_view(rect)
                rect = rect.bounding_rect if rect.respond_to?(:bounding_rect)
                width = [allocated_width, 1].max
                height = [allocated_height, 1].max
                if rect.null? || rect.width <= 0 || rect.height <= 0
                    self.zoom = 1.0
                    center_on(rect.center) unless rect.null?
                    return
                end

                @zoom = [width / rect.width, height / rect.height].min * 0.95
                @zoom = [[@zoom, 0.05].max, 50.0].min
                center_on(rect.center)
            end
            alias fitInView fit_in_view

            def center_on(point)
                width = [allocated_width, 1].max
                height = [allocated_height, 1].max
                @pan_x = width / 2.0 - point.x * @zoom
                @pan_y = height / 2.0 - point.y * @zoom
                queue_draw
            end

            # Convert widget coordinates to scene coordinates
            def to_scene(x, y)
                PointF.new((x - @pan_x) / @zoom, (y - @pan_y) / @zoom)
            end

            # The item under the given widget coordinates
            def item_at(x, y)
                return unless scene

                point = to_scene(x, y)
                scene.item_at(point.x, point.y)
            end

            def allocated_width
                w = width
                w.positive? ? w : @view_width
            end

            def allocated_height
                h = height
                h.positive? ? h : @view_height
            end

            private

            def sync_scroll
                @syncing_scroll = true
                yield
            ensure
                @syncing_scroll = false
            end

            # Pan the view to follow the given scrollbar value(s)
            def scroll_to(horizontal_value, vertical_value)
                return if @syncing_scroll

                @pan_x = -@content_min_x - horizontal_value unless horizontal_value.nil?
                @pan_y = -@content_min_y - vertical_value unless vertical_value.nil?
                @needs_center = false
                queue_draw
            end

            # Recompute the scrollbar ranges from the scene bounds and zoom
            def update_scroll_ranges
                return unless @horizontal_adjustment

                min_x, min_y, max_x, max_y = content_bounds
                @content_min_x = min_x - SCROLL_PADDING
                @content_min_y = min_y - SCROLL_PADDING

                sync_scroll do
                    configure_adjustment(@horizontal_adjustment, @content_min_x,
                                         max_x + SCROLL_PADDING, -@pan_x, @view_width)
                    configure_adjustment(@vertical_adjustment, @content_min_y,
                                         max_y + SCROLL_PADDING, -@pan_y, @view_height)
                end
            end

            # The scene bounds in widget coordinates for the current zoom,
            # expanded to at least cover the viewport
            def content_bounds
                width = [@view_width, 1].max.to_f
                height = [@view_height, 1].max.to_f
                bbox = scene&.items_bounding_rect
                if !bbox || bbox.null? || bbox.width <= 0 || bbox.height <= 0
                    return [0.0, 0.0, width, height]
                end

                [
                    [bbox.x * @zoom, 0.0].min,
                    [bbox.y * @zoom, 0.0].min,
                    [bbox.x * @zoom + bbox.width * @zoom, width].max,
                    [bbox.y * @zoom + bbox.height * @zoom, height].max
                ]
            end

            def configure_adjustment(adjustment, content_min, content_max, offset, page)
                page = [page.to_f, 1.0].max
                upper = [content_max - content_min, page].max
                adjustment.upper = upper
                adjustment.page_size = page
                adjustment.value = clamp(offset - content_min, 0.0, upper - page)
            end

            def clamp(value, min, max)
                [[value, min].max, max].min
            end

            def setup_draw
                set_draw_func do |_area, cr|
                    draw_scene(cr)
                end
            end

            def draw_scene(cr)
                cr.set_source_rgb(1, 1, 1)
                cr.paint
                return unless scene

                if @needs_center
                    rect = scene.items_bounding_rect
                    unless rect.null? || rect.width <= 0 || rect.height <= 0
                        center_on(rect.center)
                        @needs_center = false
                    end
                end

                update_scroll_ranges

                cr.save
                cr.translate(@pan_x, @pan_y)
                cr.scale(@zoom, @zoom)
                scene.draw(cr)
                cr.restore
            end

            def setup_controllers
                click = Gtk::GestureClick.new
                click.set_button(1)
                click.signal_connect("pressed") do |_gesture, n_press, x, y|
                    handle_double_click(x, y) if n_press == 2
                end
                add_controller(click)

                right_click = Gtk::GestureClick.new
                right_click.set_button(3)
                right_click.signal_connect("pressed") do |_gesture, _n_press, x, y|
                    handle_right_click(x, y)
                end
                add_controller(right_click)

                drag = Gtk::GestureDrag.new
                drag.signal_connect("drag-begin") do |_gesture, _start_x, _start_y|
                    @drag_start_x = @pan_x
                    @drag_start_y = @pan_y
                end
                drag.signal_connect("drag-update") do |_gesture, offset_x, offset_y|
                    @pan_x = @drag_start_x + offset_x
                    @pan_y = @drag_start_y + offset_y
                    @needs_center = false
                    update_scroll_ranges
                    queue_draw
                end
                add_controller(drag)

                # A plain wheel scrolls vertically, Shift+wheel horizontally.
                scroll = Gtk::EventControllerScroll.new(:both_axes)
                scroll.signal_connect("scroll") do |controller, delta_x, delta_y|
                    handle_scroll(controller, delta_x, delta_y)
                end
                add_controller(scroll)
            end

            # Pan the view following a mouse-wheel event
            #
            # A plain wheel scrolls vertically, Shift+wheel scrolls
            # horizontally. Some platforms report Shift+wheel as a
            # horizontal event (delta_x != 0) rather than a vertical one with
            # the Shift modifier set, so both are handled.
            def handle_scroll(controller, delta_x, delta_y)
                mods = controller.current_event&.modifier_state
                shift = mods && (mods & Gdk::ModifierType::SHIFT_MASK) != 0
                if shift || (delta_y == 0 && delta_x != 0)
                    delta = delta_y != 0 ? delta_y : delta_x
                    @horizontal_adjustment.value += delta * WHEEL_SCROLL_STEP
                else
                    @vertical_adjustment.value += delta_y * WHEEL_SCROLL_STEP
                end
                true
            end

            def handle_double_click(x, y)
                return unless on_double_click

                on_double_click.call(item_at(x, y))
            end

            def handle_right_click(x, y)
                return unless on_right_click

                on_right_click.call(item_at(x, y), x, y)
            end
        end
    end
end
