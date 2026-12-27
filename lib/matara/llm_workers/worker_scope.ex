defmodule Matara.LlmWorkers.WorkerScope do
  @moduledoc "Who an LLM Worker is when it acts on its Work Item."

  alias Matara.Access.Principal
  alias Matara.Access.Scope

  def principal(work_item_id), do: %Principal{kind: "worker", id: to_string(work_item_id)}

  def scope(work_item_id), do: work_item_id |> principal() |> Scope.for_principal()
end
