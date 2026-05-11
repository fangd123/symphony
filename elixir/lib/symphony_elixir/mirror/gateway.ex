defmodule SymphonyElixir.Mirror.Gateway do
  @moduledoc """
  Behaviour for the downstream sink that receives rendered workpads.

  The real implementation (added in a later milestone) resolves a Plane issue
  and calls `update_comment`. Tests use a fake that records calls.
  """

  alias SymphonyElixir.Mirror.SessionStore

  @type session :: SessionStore.session()
  @type body :: String.t()
  @type reason :: term()

  @callback write(session(), body()) :: :ok | {:error, reason()}
end
