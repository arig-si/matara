defmodule ACP2.SessionNotification do
  @moduledoc false
  alias ACP2.ConfigOptionUpdate
  alias ACP2.StateUpdate
  alias ACP2.UsageUpdate

  @updates %{
    "config_option_update" => ConfigOptionUpdate,
    "state_update" => StateUpdate,
    "usage_update" => UsageUpdate
  }

  @enforce_keys [:session_id, :update]
  defstruct [:session_id, :update]

  def parse(%{"sessionId" => session_id, "update" => %{"sessionUpdate" => kind} = update})
      when is_binary(session_id) and is_map_key(@updates, kind) do
    with {:ok, update} <- @updates[kind].parse(update),
         do: {:ok, %__MODULE__{session_id: session_id, update: update}}
  end

  def parse(_wire), do: {:error, :malformed}
end
