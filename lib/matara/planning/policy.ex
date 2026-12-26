defmodule Matara.Planning.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope
  alias Matara.Work

  @impl true
  def authorize(:create_work_plan, scope, work_item) do
    Work.customer?(work_item, scope) ||
      forbidden("Only the Customer of Work Item #{work_item.id} can create its Work Plan.")
  end

  def authorize(:upsert_work_plan, scope, work_item) do
    Work.worker?(work_item, scope) ||
      forbidden("Only the Worker of Work Item #{work_item.id} can change its Work Plan.")
  end

  def authorize(:subscribe_work_plans, %Scope{kind: :user}, _work_order), do: true

  def authorize(:subscribe_work_plans, _scope, work_order),
    do: forbidden("Only a user can subscribe to the Work Plans of Work Order #{work_order.id}.")

  def authorize(_action, _scope, _params), do: false

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
