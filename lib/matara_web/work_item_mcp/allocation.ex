defmodule MataraWeb.WorkItemMcp.Allocation do
  @moduledoc false

  import Matara.Money, only: [format: 1]

  alias Matara.CrossContext
  alias Matara.Money
  alias Matara.Work

  def call("create_work_item", scope, args) do
    with {:ok, amount} <- Money.parse(args["budget"], "budget"),
         attrs = Map.take(args, ~w(supplier title request acceptance profile attachments)),
         attrs = attrs |> Map.put("budget_nano", amount) |> omit_nil_attachments(),
         id = to_string(Work.new_work_item_id()),
         {:ok, work_order, version} <-
           Work.create_child_work_item(scope, scope.subject_id, Map.put(attrs, "id", id)),
         :ok <- Work.await_work_items(work_order.id, version),
         {:ok, child} <- Work.acted_work_item(id) do
      {:ok,
       "Created Work Item #{child.id} for #{args["supplier"]} with budget #{format(amount)} " <>
         "and profile #{child.profile || "none"}. Its state is #{child.state}. " <>
         "Its result will arrive in your inbox."}
    end
  end

  def call("budget", scope, _args) do
    with {:ok, %{allocation: allocation, children: children}} <-
           Work.fetch_budget(scope, scope.subject_id) do
      {:ok,
       "Your Work Item #{scope.subject_id}: budget #{format(allocation.budget_nano)}, spent #{format(allocation.spent_nano)} " <>
         "(including what your items spent), unallocated #{format(allocation.unallocated_nano)}." <>
         children_text(children)}
    end
  end

  def call("add_budget", scope, args) do
    with {:ok, amount} <- Money.parse(args["amount"], "amount"),
         {:ok, child} <-
           CrossContext.act_on_item(scope, args["item_id"], "change_budget", %{
             "delta_nano" => amount
           }) do
      {:ok,
       "Added #{format(amount)} to Work Item #{child.id}. Its budget is now #{format(child.budget_nano)} " <>
         "(spent #{format(child.spent_nano)}), state #{child.state}."}
    end
  end

  defp omit_nil_attachments(%{"attachments" => nil} = attrs), do: Map.delete(attrs, "attachments")
  defp omit_nil_attachments(attrs), do: attrs

  defp children_text([]), do: "\nYou have created no items."

  defp children_text(children) do
    "\nItems you created:" <>
      Enum.map_join(children, fn child ->
        "\n- Work Item #{child.id} for #{child.supplier} \"#{child.title}\": budget #{format(child.budget_nano)}, " <>
          "spent #{format(child.spent_nano)}, state #{child.state}"
      end)
  end
end
