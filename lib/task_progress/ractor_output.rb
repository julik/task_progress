# frozen_string_literal: true
# rbs_inline: enabled

class TaskProgress
  # Sends each batch to a Ractor::Port, or anything else that takes them with `<<`, as a deep
  # frozen copy - for a tree built inside a Ractor and mounted outside it: `mount << port.receive`.
  # It sends every batch there is, so wrap it in a BufferedOutput. TaskProgress.report_to does
  # all of this for you. Ruby 4.0 and up only
  class RactorOutput
    # @rbs!
    #   # A Ractor::Port, or whatever else passes things between Ractors
    #   interface _Port
    #     def <<: (untyped) -> untyped
    #   end

    # @rbs @port: _Port

    # Sends to a `Ractor::Port`, or anything with `<<`. Raises NotImplementedError before Ruby 4.0
    #: (_Port) -> void
    def initialize(port)
      TaskProgress.needs_ractors!
      @port = port
    end

    # Sends a deep frozen copy of the batch to the port
    #: (Batch, Log) -> void
    def call(batch, _log)
      @port << ::Ractor.make_shareable(batch, copy: true)
    end
  end
end
