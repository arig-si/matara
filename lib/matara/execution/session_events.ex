defmodule Matara.Execution.SessionEvents do
  @moduledoc "What happens to a session and its Workbench, as it happens: `{:execution_session, session_id, event}` on the topic of that session. That a session was asked for something is `{:session_changed, session_id}` on the topic of all sessions."

  @changes "execution_session_changes"

  def subscribe(session_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(session_id))

  def unsubscribe(session_id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(session_id))

  def publish(session_id, event) do
    session_id = to_string(session_id)

    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(session_id),
      {:execution_session, session_id, event}
    )
  end

  def subscribe_to_changes, do: Phoenix.PubSub.subscribe(Matara.PubSub, @changes)

  def publish_change(session_id),
    do:
      Phoenix.PubSub.broadcast(Matara.PubSub, @changes, {:session_changed, to_string(session_id)})

  defp topic(session_id), do: "execution_session:#{session_id}"
end
