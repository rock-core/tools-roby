# frozen_string_literal: true

require "roby/test/self"
require "roby/gtk/geometry"

# Tests for the GTK/Cairo-based GUI support code.
#
# The tests deliberately avoid requiring "gtk4": the test environment is not
# guaranteed to have a display server available. Only the display-independent
# pieces (the geometry helpers and the Cairo-based scene) are exercised here.
class TC_GUI < Minitest::Test
    def test_color_parses_hex
        color = Roby::GTK::Color.new("#102030")
        assert_equal 0x10, color.red
        assert_equal 0x20, color.green
        assert_equal 0x30, color.blue
        assert_equal "#102030", color.name
    end

    def test_color_parses_short_hex
        color = Roby::GTK::Color.new("#abc")
        assert_equal 0xaa, color.red
        assert_equal 0xbb, color.green
        assert_equal 0xcc, color.blue
        assert_equal "#aabbcc", color.name
    end

    def test_color_parses_named_colors
        assert_equal Roby::GTK::Color.new("#ff0000"), Roby::GTK::Color.new("red")
        assert_equal Roby::GTK::Color.new("#000000"), Roby::GTK::Color.new("black")
    end

    def test_color_rejects_unknown_spec
        assert_raises(ArgumentError) { Roby::GTK::Color.new("not-a-color") }
    end

    def test_point_arithmetic
        p1 = Roby::GTK::PointF.new(1, 2)
        p2 = Roby::GTK::PointF.new(3, 5)
        assert_equal Roby::GTK::PointF.new(4, 7), p1 + p2
        assert_equal Roby::GTK::PointF.new(-2, -3), p1 - p2
        assert_equal [1, 2], p1.to_a
    end

    def test_rect_union_with_null
        rect = Roby::GTK::RectF.new(1, 2, 3, 4)
        null = Roby::GTK::RectF.new
        assert null.null?

        union = rect | null
        assert_equal [1, 2, 3, 4], union.to_a

        union = null | rect
        assert_equal [1, 2, 3, 4], union.to_a
    end

    def test_rect_union
        r1 = Roby::GTK::RectF.new(0, 0, 10, 10)
        r2 = Roby::GTK::RectF.new(5, 5, 10, 10)
        union = r1 | r2
        assert_equal [0, 0, 15, 15], union.to_a
    end

    def test_rect_contains
        rect = Roby::GTK::RectF.new(0, 0, 10, 10)
        assert rect.contains?(Roby::GTK::PointF.new(5, 5))
        assert rect.contains?(Roby::GTK::PointF.new(0, 0))
        assert rect.contains?(Roby::GTK::PointF.new(10, 10))
        refute rect.contains?(Roby::GTK::PointF.new(11, 5))
        refute Roby::GTK::RectF.new.contains?(Roby::GTK::PointF.new(0, 0))
    end

    def test_rect_from_two_points
        rect = Roby::GTK::RectF.new(
            Roby::GTK::PointF.new(10, 20), Roby::GTK::PointF.new(4, 6)
        )
        assert_equal [4, 6, 6, 14], rect.to_a
    end

    def test_rect_center
        rect = Roby::GTK::RectF.new(0, 0, 10, 20)
        assert_equal Roby::GTK::PointF.new(5, 10), rect.center
    end

    def test_rect_adjust
        rect = Roby::GTK::RectF.new(10, 10, 10, 10)
        rect.adjust(2, 3, 4, 5)
        assert_equal [12, 13, 12, 12], rect.to_a
    end
end
