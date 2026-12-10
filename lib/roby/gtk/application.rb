# frozen_string_literal: true

require "gtk4"

module Roby
    # Roby's GTK4-based graphical user interface
    module GTK
        class << self
            # The {Gtk::Application} that manages the display windows, if any
            attr_accessor :application
        end

        # Process all the events that are already pending in the default GTK
        # main context
        #
        # This is used to keep the UI responsive (and let it redraw) while a
        # long, blocking operation such as log file analysis is running. Unlike
        # {run_modal}, it does not start a nested main loop: it processes
        # whatever is ready and returns.
        def self.pump_events
            context = GLib::MainContext.default
            context.iteration(false) while context.pending?
        end

        # Run +dialog+ modally and return the response ID the user selected
        #
        # GTK4 removed Gtk::Dialog#run, so this re-implements it on top of a
        # nested main loop.
        def self.run_modal(dialog)
            loop = GLib::MainLoop.new(nil, false)
            response = nil
            dialog.signal_connect("response") do |dlg, id|
                response = id
                dlg.close
                loop.quit
            end
            dialog.present
            loop.run
            response
        end
    end
end
