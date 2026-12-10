# frozen_string_literal: true

require "cairo"

module Roby
    module GTK
        # Minimal replacement for Qt::FontMetrics
        #
        # Text is rendered (and measured) with the Cairo "toy" text API, which
        # does not require a display and is therefore usable both for drawing
        # and for computing layouts.
        class CanvasFontMetrics
            def initialize(size = 10)
                @size = size
            end

            attr_reader :size

            def self.scratch_context
                @scratch_context ||= (
                    surface = Cairo::ImageSurface.new(Cairo::FORMAT_ARGB32, 1, 1)
                    context = Cairo::Context.new(surface)
                    context.select_font_face("sans")
                    context
                )
            end

            def context
                CanvasFontMetrics.scratch_context
            end

            def width(string)
                context.set_font_size(@size)
                string.to_s.split("\n").map do |line|
                    context.text_extents(line).x_advance
                end.max || 0.0
            end

            def height
                (@size * 1.2).ceil
            end

            def ascent
                @size
            end

            def descent
                (@size * 0.2).ceil
            end

            # Number of lines of a (possibly multi-line) string
            def self.line_count(string)
                string.to_s.split("\n", -1).size
            end
        end
    end
end
