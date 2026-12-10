# frozen_string_literal: true

require "cairo"
require "roby/gtk/geometry"
require "roby/gtk/text_metrics"

module Roby
    module GTK
        # A very small scene-graph implementation backed by Cairo
        #
        # It replaces the subset of QGraphicsScene / QGraphicsItem that the
        # relation view used. Items are drawn through {#draw} using a Cairo
        # context. Supports:
        #
        # * absolute positioning through nested items
        # * z-ordering between top-level items
        # * rectangles, ellipses, polygons, lines and text
        # * a rotated polygon/line combination used for arrows
        class CanvasScene
            attr_reader :items
            attr_accessor :view

            def initialize
                @items = []
            end

            def add_item(item)
                @items << item
                item
            end

            def remove_item(item)
                @items.delete(item)
                item.parent_item = nil if item.parent_item
                item
            end

            def add_rect(rect = nil, pen = nil, brush = nil)
                item = RectItem.new(self)
                item.rect = rect || RectF.new
                item.pen = pen
                item.brush = brush
                add_item(item)
            end

            def add_ellipse(x, y = nil, width = nil, height = nil)
                item = EllipseItem.new(self)
                item.rect =
                    if y.nil?
                        RectF.new(x)
                    else
                        RectF.new(x, y, width, height)
                    end
                add_item(item)
            end

            def add_text(string)
                item = TextItem.new(self)
                item.plain_text = string
                add_item(item)
            end

            def add_line(line = nil, pen = nil)
                item = LineItem.new(self)
                item.line = line
                item.pen = pen
                add_item(item)
            end

            def add_polygon(points, pen = nil, brush = nil)
                item = PolygonItem.new(self)
                item.points = points
                item.pen = pen
                item.brush = brush
                add_item(item)
            end

            def add_arrow(size)
                item = ArrowItem.new(self, size)
                @arrow_id ||= 0
                id = (@arrow_id += 1).to_s
                item.set_data(0, id)
                item.line.set_data(0, id)
                add_item(item)
            end

            # The bounding rectangle of all displayed items (in scene
            # coordinates)
            def items_bounding_rect
                @items.inject(RectF.new) do |rect, item|
                    next rect unless item.effectively_visible?

                    rect | item.scene_bounding_rect
                end
            end

            def scene_rect
                items_bounding_rect
            end

            def width
                items_bounding_rect.width
            end

            def height
                items_bounding_rect.height
            end

            # Request a redraw of the associated view
            def update(_rect = nil)
                @view&.queue_draw
            end

            # Find the topmost item that contains the given scene point
            def item_at(x, y)
                point = PointF.new(x, y)
                candidates = @items.find_all(&:effectively_visible?)
                candidates.sort_by { |item| -item.z_value }.find do |item|
                    item.contains_scene_point?(point)
                end
            end

            def draw(cr)
                @items.sort_by(&:z_value).each do |item|
                    # Child items are drawn by their parent's #draw_tree. They are
                    # kept in @items so that their extent is accounted for in
                    # #items_bounding_rect, but must not be drawn a second time
                    # here (which would show them at their unparented position).
                    next if item.parent_item

                    item.draw_tree(cr)
                end
            end
        end

        # Base class for all scene items
        class SceneItem
            attr_accessor :brush, :pen, :z_value, :parent_item, :selected, :text

            def initialize(scene)
                @scene = scene
                @brush = nil
                @pen = nil
                @z_value = 0
                @visible = true
                @selected = false
                @parent_item = nil
                @children = []
                @pos = PointF.new(0, 0)
                @rect = RectF.new
                @data = {}
                @text = nil
            end

            attr_reader :scene, :children, :pos, :rect

            def visible?
                @visible
            end

            attr_writer :visible

            # Whether the item is visible, taking its parent chain into account
            #
            # Child items (e.g. labels) keep their own @visible flag set, but
            # are not rendered nor accounted for when an ancestor is hidden. This
            # is what makes hiding a task hide its labels (and event subtrees)
            # both visually and in the computed canvas bounds.
            def effectively_visible?
                return false unless visible?

                !parent_item || parent_item.effectively_visible?
            end

            def add_child(child)
                @children << child
            end

            def remove_child(child)
                @children.delete(child)
            end

            def parent_item=(parent)
                @parent_item.remove_child(self) if @parent_item
                @parent_item = parent
                parent.add_child(self) if parent
            end

            def set_data(key, value)
                @data[key] = value
            end

            def data(key)
                @data[key]
            end

            def pos=(value)
                @pos = value.kind_of?(PointF) ? PointF.new(value.x, value.y) : value
            end

            def rect=(value)
                @rect = value.kind_of?(RectF) ? value : RectF.new(value)
            end

            def set_pos(x, y = nil)
                @pos = if x.kind_of?(PointF)
                           PointF.new(x.x, x.y)
                       else
                           PointF.new(x, y)
                       end
            end

            def translate(x, y = nil)
                @pos = if x.kind_of?(PointF)
                           PointF.new(@pos.x + x.x, @pos.y + x.y)
                       else
                           PointF.new(@pos.x + x, @pos.y + y)
                       end
                self
            end

            # Position in scene (absolute) coordinates
            def absolute_pos
                return PointF.new(@pos.x, @pos.y) unless @parent_item

                parent = @parent_item.absolute_pos
                PointF.new(parent.x + @pos.x, parent.y + @pos.y)
            end

            # Bounding rectangle in local coordinates
            def bounding_rect
                @rect
            end

            # Bounding rectangle in scene coordinates
            def scene_bounding_rect
                abs = absolute_pos
                RectF.new(abs.x + @rect.x, abs.y + @rect.y, @rect.width, @rect.height)
            end

            # Bounding rectangle of children, in this item's coordinates
            def children_bounding_rect
                own = absolute_pos
                @children.inject(RectF.new) do |rect, child|
                    next rect unless child.visible?

                    child_abs = child.absolute_pos
                    local = RectF.new(child_abs.x - own.x, child_abs.y - own.y,
                                      child.bounding_rect.width, child.bounding_rect.height)
                    rect | local
                end
            end

            def map_rect_to_scene(rect)
                abs = absolute_pos
                RectF.new(abs.x + rect.x, abs.y + rect.y, rect.width, rect.height)
            end

            def map_to_scene(point)
                abs = absolute_pos
                PointF.new(abs.x + point.x, abs.y + point.y)
            end

            def contains_scene_point?(point)
                return false if scene_bounding_rect.contains?(point)

                @children.any? do |child|
                    child.visible? && child.contains_scene_point?(point)
                end
            end

            def draw_tree(cr)
                return unless visible?

                cr.save
                apply_transform(cr)
                draw_geometry(cr)
                @children.sort_by(&:z_value).each { |child| child.draw_tree(cr) }
                cr.restore
            end

            def apply_transform(cr)
                cr.translate(@pos.x, @pos.y)
            end

            def draw_geometry(_cr); end

            protected

            def apply_stroke(cr, pen)
                return unless pen

                pen.color.apply(cr)
                cr.set_line_width(pen.width)
                if pen.dot?
                    cr.set_dash([3, 3])
                else
                    cr.set_dash([])
                end
            end

            def apply_fill(cr, brush)
                brush.color&.apply(cr) if brush
            end

            def draw_rect_shape(cr, rect, brush, pen)
                return if rect.null? || (rect.width == 0 && rect.height == 0)

                if brush && brush.color
                    apply_fill(cr, brush)
                    cr.rectangle(rect.x, rect.y, rect.width, rect.height)
                    cr.fill
                    draw_hatch(cr, rect) if brush.style == :b_diag
                end
                return unless pen

                apply_stroke(cr, pen)
                cr.rectangle(rect.x, rect.y, rect.width, rect.height)
                cr.stroke
            end

            def draw_hatch(cr, rect)
                cr.save
                cr.rectangle(rect.x, rect.y, rect.width, rect.height)
                cr.clip
                cr.set_source_rgb(1, 1, 1)
                cr.set_line_width(1)
                step = 6
                x = rect.x - rect.height
                while x < (rect.x + rect.width)
                    cr.move_to(x, rect.y + rect.height)
                    cr.line_to(x + rect.height, rect.y)
                    x += step
                end
                cr.stroke
                cr.restore
            end
        end

        # A filled / stroked rectangle
        class RectItem < SceneItem
            def draw_geometry(cr)
                draw_rect_shape(cr, @rect, @brush, @pen)
            end
        end

        # A filled / stroked ellipse
        class EllipseItem < SceneItem
            def draw_geometry(cr)
                return if @rect.null?

                cx = @rect.x + @rect.width / 2.0
                cy = @rect.y + @rect.height / 2.0
                rx = @rect.width / 2.0
                ry = @rect.height / 2.0
                cr.save
                cr.translate(cx, cy)
                cr.scale(rx, ry)
                if @brush && @brush.color
                    apply_fill(cr, @brush)
                    cr.arc(0, 0, 1, 0, 2 * Math::PI)
                    cr.fill
                end
                if @pen
                    apply_stroke(cr, @pen)
                    cr.arc(0, 0, 1, 0, 2 * Math::PI)
                    cr.stroke
                end
                cr.restore
            end
        end

        # A text item
        class TextItem < SceneItem
            FONT_SIZE = 10
            # Padding around the rendered text. This matches the default
            # QTextDocument margin that the original Qt QGraphicsTextItem
            # added, which provided the visible spacing around labels.
            MARGIN = 4

            attr_accessor :plain_text

            def initialize(scene)
                super
                @plain_text = ""
            end

            def text
                @plain_text
            end

            def plain_text=(value)
                @plain_text = value.to_s
            end

            def metrics
                @metrics ||= CanvasFontMetrics.new(FONT_SIZE)
            end

            def bounding_rect
                lines = CanvasFontMetrics.line_count(@plain_text)
                RectF.new(0, 0,
                          metrics.width(@plain_text) + 2 * MARGIN,
                          metrics.height * lines + 2 * MARGIN)
            end

            def draw_geometry(cr)
                return if @plain_text.nil? || @plain_text.empty?

                cr.select_font_face("sans")
                cr.set_font_size(FONT_SIZE)
                color = (@pen && @pen.color) || Color.new("black")
                color.apply(cr)
                line_height = metrics.height
                baseline = MARGIN + metrics.ascent
                @plain_text.each_line("\n").with_index do |line, i|
                    cr.move_to(MARGIN, baseline + i * line_height)
                    cr.show_text(line.chomp)
                end
            end
        end

        # A line segment
        class LineItem < SceneItem
            attr_accessor :line

            def initialize(scene)
                super
                @line = nil
            end

            def set_line(x1, y1, x2, y2)
                @line = LineF.new(x1, y1, x2, y2)
            end

            def bounding_rect
                return RectF.new unless @line

                RectF.new(PointF.new(@line.x1, @line.y1),
                          PointF.new(@line.x2, @line.y2))
            end

            def draw_geometry(cr)
                return unless @line

                cr.move_to(@line.x1, @line.y1)
                cr.line_to(@line.x2, @line.y2)
                return unless @pen

                apply_stroke(cr, @pen)
                cr.stroke
            end
        end

        # A polygon
        class PolygonItem < SceneItem
            attr_accessor :points

            def initialize(scene)
                super
                @points = []
            end

            def bounding_rect
                @points.inject(RectF.new) { |rect, p| rect | RectF.new(p, p) }
            end

            def draw_geometry(cr)
                return if @points.empty?

                cr.move_to(@points.first.x, @points.first.y)
                @points[1..-1].each { |p| cr.line_to(p.x, p.y) }
                cr.close_path
                if @brush && @brush.color
                    apply_fill(cr, @brush)
                    cr.fill_preserve
                end
                if @pen
                    apply_stroke(cr, @pen)
                    cr.stroke
                else
                    cr.new_path
                end
            end
        end

        # The arrow used to display relations
        #
        # It is a line ending in a polygon (the arrow head). It can be moved
        # and rotated as a whole, which is what the relation canvas uses to
        # orient arrows between two objects.
        class ArrowItem < SceneItem
            attr_reader :line, :points

            def initialize(scene, size)
                super(scene)
                @size = size
                @angle = 0.0
                @line = LineItem.new(scene)
                @points = [PointF.new(0, 0),
                           PointF.new(-size, size / 2.0),
                           PointF.new(-size, -size / 2.0)]
            end

            def pen=(pen)
                @pen = pen
                @line.pen = pen if @line
            end

            def reset_matrix
                @pos = PointF.new(0, 0)
                @angle = 0.0
            end
            alias resetMatrix reset_matrix

            def rotate(degrees)
                @angle += degrees * Math::PI / 180.0
            end

            def apply_transform(cr)
                cr.translate(@pos.x, @pos.y)
                cr.rotate(@angle)
            end

            def bounding_rect
                line_bb = @line ? @line.bounding_rect : RectF.new
                @points.inject(line_bb) { |rect, p| rect | RectF.new(p, p) }
            end

            def draw_geometry(cr)
                @line.draw_tree(cr) if @line
                cr.move_to(@points.first.x, @points.first.y)
                @points[1..-1].each { |p| cr.line_to(p.x, p.y) }
                cr.close_path
                if @brush && @brush.color
                    apply_fill(cr, @brush)
                    cr.fill_preserve
                end
                if @pen
                    apply_stroke(cr, @pen)
                    cr.stroke
                else
                    cr.new_path
                end
            end
        end
    end
end
