defmodule Matara.Execution.Events do
  @moduledoc "Tells that something happened in the session of a Harness, as `{:updated, harness}`. The Harness comes without the messages of its session."

  alias Matara.Execution.Harness

  @topic "execution_harnesses"

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, @topic)

  def publish(%Harness{} = harness),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        @topic,
        {:updated, Ecto.reset_fields(harness, [:messages])}
      )
end
