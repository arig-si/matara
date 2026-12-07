defmodule Matara.Work.Evented.InboxFollower do
  @moduledoc """
  Follows the inbox of one Work Item for its owner process and sends it
  `{:work_item_inbox, work_item_id, frames}` when the Work Item's state or its
  number of pending entries changes. The first message describes the inbox as
  it is. The follower stops after it reports that the Work Item is accepted or
  cancelled, or when its owner exits.

  It subscribes first and then rebuilds the inbox, so a batch from the
  subscription may hold events the rebuild already counted; those are skipped
  by their version. `subscribe`, `rebuild` and `ack` are the follower's way to
  the store: `subscribe.()` subscribes the calling process, `rebuild.()` returns
  `{inbox, version}` and `ack.(version)` acknowledges a batch.
  """

  use GenServer, restart: :temporary

  alias Matara.Work.WorkOrder.Inbox

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    owner = Keyword.fetch!(opts, :owner)
    Process.monitor(owner)

    with {:ok, _subscription} <- Keyword.fetch!(opts, :subscribe).() do
      {inbox, _version} = Keyword.fetch!(opts, :rebuild).()

      state = %{
        owner: owner,
        inbox: inbox,
        ack: Keyword.fetch!(opts, :ack),
        decode: Keyword.fetch!(opts, :decode)
      }

      tell(state, Inbox.frames(nil, inbox))
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_info({:events, events}, state) do
    {inbox, frames} = Enum.reduce(events, {state.inbox, []}, &follow(&1, &2, state.decode))
    state.ack.(List.last(events).event_number)
    state = %{state | inbox: inbox}

    case tell(state, frames) do
      {:ok, state} -> {:noreply, state}
      :ignore -> {:stop, :normal, state}
    end
  end

  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state),
    do: {:stop, :normal, state}

  defp follow(recorded, {inbox, frames}, decode) do
    if recorded.event_number <= inbox.version do
      {inbox, frames}
    else
      after_event = Inbox.apply_event(inbox, decode.(recorded))
      {after_event, frames ++ Inbox.frames(inbox, after_event)}
    end
  end

  defp tell(state, []), do: {:ok, state}

  defp tell(state, frames) do
    send(state.owner, {:work_item_inbox, state.inbox.work_item_id, frames})
    if Inbox.final?(state.inbox), do: :ignore, else: {:ok, state}
  end
end
