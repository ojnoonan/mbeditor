# frozen_string_literal: true

require "open3"

module Mbeditor
  module ProcessRunner
    module_function

    class TimeoutError < StandardError; end

    CHUNK_BYTES = 64 * 1024
    READER_GRACE = 2
    private_constant :CHUNK_BYTES, :READER_GRACE

    # Known subprocess executables, by basename, mapped to a fixed audit Symbol.
    # Anything unlisted — including a host-configured command like
    # `rubocop_command` — is :other. Interning the executable string instead
    # would launder host data through the audit log's Symbol-only guard.
    TOOL_SYMBOLS = {
      "git" => :git,
      "rg" => :rg,
      "grep" => :grep,
      "rubocop" => :rubocop,
      "haml-lint" => :haml_lint,
      "haml_lint" => :haml_lint,
      "rspec" => :rspec,
      "rails" => :rails,
      "bundle" => :bundle,
      "ruby" => :ruby
    }.freeze
    private_constant :TOOL_SYMBOLS

    def tool_symbol(cmd)
      TOOL_SYMBOLS[File.basename(Array(cmd).first.to_s)] || :other
    end
    private_class_method :tool_symbol

    # +max_bytes+ bounds how much of each stream is kept in memory (nil =
    # unbounded). Anything past the cap is still read and discarded — stopping
    # would block the child on a full pipe and hang the wait below.
    def call(cmd, timeout: nil, env: {}, stdin_data: nil, chdir: nil, max_bytes: nil)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      out = +""
      err = +""
      exit_status = nil
      timed_out = false

      opts = { pgroup: true }
      opts[:chdir] = chdir if chdir

      Mbeditor.without_reload_lock do
        Open3.popen3(env, *cmd, **opts) do |stdin, stdout, stderr, wait_thr|
          # Readers first: a child that fills its stdout before it has read all
          # of stdin would otherwise deadlock against the write below.
          out_thread = Thread.new { drain(stdout, max_bytes) { |v| out = v } }
          err_thread = Thread.new { drain(stderr, max_bytes) { |v| err = v } }

          begin
            stdin.write(stdin_data) if stdin_data
          rescue Errno::EPIPE
            nil # child exited without reading it all; its status says why
          ensure
            stdin.close
          end

          # A deadline join rather than a timer thread: a timer racing normal
          # exit could flag a timeout (and SIGKILL a recycled pid) after the
          # process had already succeeded. The reader threads above keep the
          # pipes drained meanwhile, so this cannot deadlock.
          if timeout
            deadline  = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
            timed_out = !wait_thr.join(timeout)

            # A grandchild that inherited the pipe holds it open after the child
            # exits, so the unbounded joins below could outlive the process
            # itself. Bound them by the same deadline the timer thread enforced.
            remaining = [deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max
            overrun   = !out_thread.join(remaining) || !err_thread.join(remaining)

            if timed_out || overrun
              begin
                Process.kill("-KILL", wait_thr.pid)
              rescue Errno::ESRCH
                nil
              end
            end
          end

          # A grandchild in another process group can still hold the pipes after
          # the kill; close the read ends so the readers fail out instead of
          # blocking the request forever.
          # Without a timeout the caller accepted waiting on the child.
          grace = timeout && READER_GRACE
          [[out_thread, stdout], [err_thread, stderr]].each do |thread, io|
            next if thread.join(grace)

            io.close unless io.closed?
            thread.join(grace)
          end
          exit_status = wait_thr.value
        end
      end

      raise TimeoutError, "process timed out after #{timeout}s" if timed_out

      { stdout: out, stderr: err, exit_status: exit_status }
    ensure
      # One record per spawn: `tool` is the mapped Symbol for a known
      # executable (never the raw command), `ms` wall time, `status` a
      # code-authored outcome — never the process's own output.
      AuditLog.record(:subprocess,
                      tool: tool_symbol(cmd),
                      ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round,
                      status: timed_out ? :timeout : (exit_status&.success? ? :ok : :error))
    end

    # IOError: the read end was closed under us after a kill; keep what we had.
    def drain(io, max_bytes)
      yield read_capped(io, max_bytes)
    rescue IOError
      nil
    end

    def read_capped(io, max_bytes)
      return io.read.to_s unless max_bytes

      buf = +""
      while (chunk = io.read(CHUNK_BYTES))
        buf << chunk if buf.bytesize < max_bytes
      end
      # IO#read with a length returns binary; IO#read without one applies the
      # default external encoding, and callers expect the latter.
      buf.force_encoding(Encoding.default_external)
    end
  end
end
