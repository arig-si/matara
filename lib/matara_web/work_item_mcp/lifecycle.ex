defmodule MataraWeb.WorkItemMcp.Lifecycle do
  @moduledoc false

  alias Matara.CrossContext
  alias Matara.Work

  @own_actions %{"commit_work_item" => "commit", "push_back" => "push_back"}
  @child_actions %{
    "amend_work_item" => "amend",
    "accept" => "accept",
    "reject" => "reject",
    "cancel" => "cancel",
    "retry" => "retry"
  }

  def call("ask", scope, args) do
    id = args["item_id"] || scope.subject_id

    ask_id = to_string(Work.new_ask_id())

    params = %{
      "id" => ask_id,
      "text" => args["text"],
      "wait" => args["wait"],
      "regarding_id" => args["regarding"]
    }

    with {:ok, work_order, version} <- Work.post_ask(scope, id, params),
         :ok <- Work.await_asks(work_order.id, version),
         {:ok, ask} <- Work.fetch_ask(scope, ask_id) do
      {:ok,
       "Sent Ask #{ask.id} to #{Work.ask_recipient_name(ask)}. The answer will arrive in your inbox."}
    end
  end

  def call("answer", scope, args) do
    ask_id = args["ask_id"]

    with {:ok, work_order, version} <-
           Work.answer_ask(scope, ask_id, Map.take(args, ["answer"])),
         :ok <- Work.await_asks(work_order.id, version),
         {:ok, ask} <- Work.fetch_ask(scope, ask_id) do
      {:ok, "Answered Ask #{ask.id}. It is now #{ask.state}."}
    end
  end

  def call("return_result", scope, args) do
    with {:ok, item} <-
           CrossContext.act_on_item(scope, scope.subject_id, "return", Map.take(args, ["result"])) do
      {:ok,
       "Returned the result for Work Item #{item.id} to your customer. It is now #{item.state}."}
    end
  end

  def call(name, scope, args) when is_map_key(@own_actions, name) do
    with {:ok, item} <-
           CrossContext.act_on_item(scope, scope.subject_id, @own_actions[name], args),
         {:ok, item} <- with_handoff_rounds(scope, name, item) do
      {:ok, action_text(name, item)}
    end
  end

  def call(name, scope, args) when is_map_key(@child_actions, name) do
    with {:ok, item} <-
           CrossContext.act_on_item(scope, args["item_id"], @child_actions[name], args) do
      {:ok, action_text(name, item)}
    end
  end

  defp with_handoff_rounds(scope, "push_back", item) do
    with {:ok, view} <- Work.fetch_worker_view(scope, item.id),
         do: {:ok, Map.put(item, :handoff_rounds, view.handoff_rounds)}
  end

  defp with_handoff_rounds(_scope, _name, item), do: {:ok, item}

  defp action_text("commit_work_item", %{state: "in_work", id: id}),
    do: "Committed to Work Item #{id}. It is in work. Do the work, then call return_result."

  defp action_text("commit_work_item", item),
    do: "Committed to Work Item #{item.id}. It is now #{item.state}."

  defp action_text("push_back", item),
    do:
      "Pushed back on Work Item #{item.id} (round #{item.push_back_count} of #{item.handoff_rounds}). End your turn. Your customer's reply arrives in your inbox."

  defp action_text("amend_work_item", %{push_back_count: 0, id: id}),
    do:
      "Amended Work Item #{id}. It is back in handoff with fresh rounds of push back. Its supplier reviews it and commits to it again or pushes back."

  defp action_text("amend_work_item", item),
    do: "Replied to the push back on Work Item #{item.id}. Its supplier reviews it again."

  defp action_text("accept", item), do: "Accepted Work Item #{item.id}. It is now #{item.state}."

  defp action_text("reject", item),
    do: "Rejected Work Item #{item.id}. It is back #{item.state} for attempt #{item.attempt}."

  defp action_text("cancel", item),
    do:
      "Cancelled Work Item #{item.id}. Every unaccepted descendant was also cancelled. Its supplier stops working on it."

  defp action_text("retry", item),
    do: "Asked for Work Item #{item.id} to be started again as it is. It is #{item.state}."
end
