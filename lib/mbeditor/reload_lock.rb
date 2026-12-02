# frozen_string_literal: true

module Mbeditor
  # In development every request holds a share on the dependency interlock.
  # Saving a file marks code stale, and the next request's reloader then asks
  # for the exclusive lock, which waits for every share while all new requests
  # queue behind it. A request thread parked on a subprocess, queue or V8 would
  # therefore freeze the whole host app for as long as it waits.
  #
  # This releases the calling thread's share for the duration of the block, as
  # ActiveRecord does around queries. Rails' public permit_concurrent_loads
  # only yields for :load, which does not unblock a reload, hence the direct
  # yield_shares with :unload. Keep blocks to pure waiting: autoloading an
  # application constant inside one can race an unload.
  #
  # Lives in lib/ so a reload cannot remove it mid-wait.
  def self.without_reload_lock(&block)
    lock = ActiveSupport::Dependencies.interlock.instance_variable_get(:@lock) if defined?(ActiveSupport::Dependencies.interlock)
    return yield unless lock.respond_to?(:yield_shares)

    lock.yield_shares(compatible: %i[load unload], &block)
  end
end
