# frozen_string_literal: true

module Roby
    module GTK
        # A simple RGB color, used to replace Qt::Color
        #
        # It is understood by the (Cairo based) {CanvasScene} drawing code.
        class Color
            NAMED_COLORS = {
                "black" => [0, 0, 0],
                "white" => [255, 255, 255],
                "red" => [255, 0, 0],
                "green" => [0, 128, 0],
                "blue" => [0, 0, 255],
                "gray" => [128, 128, 128],
                "grey" => [128, 128, 128],
                "yellow" => [255, 255, 0],
                "cyan" => [0, 255, 255],
                "magenta" => [255, 0, 255]
            }.freeze

            attr_reader :red, :green, :blue

            def initialize(spec)
                if spec.kind_of?(Color)
                    @red = spec.red
                    @green = spec.green
                    @blue = spec.blue
                    return
                end

                spec = spec.to_s
                if (rgb = parse_hex(spec))
                    @red, @green, @blue = rgb
                elsif (rgb = NAMED_COLORS[spec.downcase])
                    @red, @green, @blue = rgb
                else
                    raise ArgumentError, "unknown color #{spec.inspect}"
                end
            end

            def parse_hex(spec)
                case spec
                when /^#(\h\h)(\h\h)(\h\h)$/
                    [Regexp.last_match(1), Regexp.last_match(2), Regexp.last_match(3)]
                        .map { |c| c.to_i(16) }
                when /^#(\h)(\h)(\h)$/
                    [Regexp.last_match(1), Regexp.last_match(2), Regexp.last_match(3)]
                        .map { |c| (c * 2).to_i(16) }
                end
            end

            # Apply this color as the source of a Cairo context
            def apply(cr)
                cr.set_source_rgb(red / 255.0, green / 255.0, blue / 255.0)
            end

            # @return [String] the color as a #rrggbb string
            def name
                format("#%02x%02x%02x", red, green, blue)
            end

            def ==(other)
                other.kind_of?(Color) &&
                    other.red == red && other.green == green && other.blue == blue
            end
        end

        # Replacement for Qt::Brush
        class Brush
            # The pattern style. One of :solid, :b_diag
            attr_accessor :color, :style

            def initialize(color = nil)
                @color = color ? Color.new(color) : nil
                @style = :solid
            end

            def solid?
                style == :solid
            end
        end

        # Replacement for Qt::Pen
        class Pen
            # The stroke style. One of :solid, :dot
            attr_accessor :color, :style, :width

            def initialize(color = nil)
                @color = Color.new(color || "black")
                @style = :solid
                @width = 1
            end

            def dot?
                style == :dot
            end
        end

        # A 2D point, used to replace Qt::PointF
        class PointF
            attr_accessor :x, :y

            def initialize(x = 0, y = 0)
                if x.kind_of?(PointF) && y == 0
                    @x = x.x
                    @y = x.y
                else
                    @x = x
                    @y = y
                end
            end

            def +(other)
                PointF.new(x + other.x, y + other.y)
            end

            def -(other)
                PointF.new(x - other.x, y - other.y)
            end

            def to_a
                [x, y]
            end

            def ==(other)
                other.kind_of?(PointF) && other.x == x && other.y == y
            end
        end

        # A line segment, used to replace Qt::LineF
        class LineF
            attr_accessor :x1, :y1, :x2, :y2

            def initialize(x1 = 0, y1 = 0, x2 = 0, y2 = 0)
                @x1 = x1
                @y1 = y1
                @x2 = x2
                @y2 = y2
            end
        end

        # A rectangle, used to replace Qt::RectF
        #
        # In addition to being used by the drawing code, it implements the set
        # of operations that the layout code needs (unions, center, ...)
        class RectF
            attr_reader :x, :y, :width, :height

            def initialize(*args)
                @null = true
                @x = @y = @width = @height = 0.0
                case args.size
                when 0
                when 1
                    other = args[0]
                    assign(other.x, other.y, other.width, other.height)
                when 2
                    p1, p2 = args
                    p1 = p1.to_a if p1.kind_of?(PointF)
                    p2 = p2.to_a if p2.kind_of?(PointF)
                    x = [p1[0], p2[0]].min
                    y = [p1[1], p2[1]].min
                    assign(x, y, (p1[0] - p2[0]).abs, (p1[1] - p2[1]).abs)
                else
                    assign(*args.first(4))
                end
            end

            def assign(x, y, width, height)
                @x = x
                @y = y
                @width = width
                @height = height
                @null = false
                self
            end

            %i[x y width height].each do |name|
                define_method("#{name}=") do |value|
                    instance_variable_set("@#{name}", value)
                    @null = false
                end
            end

            def left=(value)
                value = value.x if value.kind_of?(PointF)
                self.width += (x - value)
                @x = value
                @null = false
            end

            def right=(value)
                value = value.x if value.kind_of?(PointF)
                self.width = value - x
                @null = false
            end

            def top=(value)
                value = value.y if value.kind_of?(PointF)
                self.height += (y - value)
                @y = value
                @null = false
            end

            def bottom=(value)
                value = value.y if value.kind_of?(PointF)
                self.height = value - y
                @null = false
            end

            def null?
                @null
            end

            # Union of two rectangles
            def |(other)
                return RectF.new(self) if other.null?

                if null?
                    RectF.new(other)
                else
                    min_x = [x, other.x].min
                    min_y = [y, other.y].min
                    max_x = [x + width, other.x + other.width].max
                    max_y = [y + height, other.y + other.height].max
                    RectF.new(min_x, min_y, max_x - min_x, max_y - min_y)
                end
            end

            def center
                PointF.new(x + width / 2.0, y + height / 2.0)
            end

            def top_left
                PointF.new(x, y)
            end
            alias topLeft top_left

            def adjust(dx1, dy1, dx2, dy2)
                @x += dx1
                @y += dy1
                @width += (dx2 - dx1)
                @height += (dy2 - dy1)
                self
            end

            def contains?(point)
                return false if null?

                point.x >= x && point.x <= (x + width) &&
                    point.y >= y && point.y <= (y + height)
            end

            def scaled(factor)
                RectF.new(x * factor, y * factor, width * factor, height * factor)
            end

            def to_a
                [x, y, width, height]
            end
        end
    end
end
