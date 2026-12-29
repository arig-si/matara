defmodule Matara.Execution.Events do
  @moduledoc "Publishes `{:updated, session}` when a Session changed. The Session comes without its messages."

  alias Matara.Execution.Session

  @topic "execution_sessions"

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, @topic)

  def publish(%Session{} = session),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        @topic,
        {:updated, Ecto.reset_fields(session, [:messages])}
      )
end
