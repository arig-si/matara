defmodule MataraWeb.CustomerMcp.Snapshot do
  @moduledoc false

  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.CustomerMcp.Trouble
  alias MataraWeb.WorkJson

  @root_cues %{"in_review" => "review", "pushed_back" => "push_back", "paused" => "budget"}

  def get(scope, %{"work_order_id" => id} = args) do
    read_snapshot(fn ->
      with {:ok, scope} <- refresh_scope(scope),
           :ok <- require_user(scope),
           order = order(Work.get_work_order!(scope, id)),
           {:ok, asks} <- ask_page(scope, order.work_order_id, page(args, "asks_after")),
           {:ok, approvals} <-
             Runtime.list_waiting_approval_requests(
               scope,
               order.work_order_id,
               page(args, "approvals_after")
             ),
           {:ok, trouble} <-
             Trouble.page(scope, order.work_order_id, page(args, "trouble_after")) do
        {:ok,
         order
         |> Map.delete(:push_back_count)
         |> Map.merge(%{
           created_at: if(order.created_at, do: DateTime.to_iso8601(order.created_at)),
           due_on: if(order.due_on, do: Date.to_iso8601(order.due_on)),
           needs_you: %{
             root: root_cue(scope, order),
             asks: asks,
             approval_requests: %{approvals | data: Enum.map(approvals.data, &approval_entry/1)}
           },
           trouble: trouble
         })}
      end
    end)
  end

  defp order(work_order) do
    root = work_order.root_work_item

    work_order
    |> then(&WorkJson.work_order_detail({&1, false}))
    |> Map.drop([:id, :approval_waiting])
    |> Map.merge(%{
      work_order_id: to_string(work_order.id),
      push_back_count: root.push_back_count,
      root: %{
        station_id: root.station_id,
        profile: root.profile,
        attempt: root.attempt,
        commitment: WorkJson.body(root.commitment_text),
        result: WorkJson.body(root.result_text),
        returned_attempt: root.returned_attempt
      }
    })
  end

  defp refresh_scope(scope) do
    case CrossContext.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, _reason} -> {:error, :unauthenticated}
    end
  end

  defp require_user(%Scope{kind: :user}), do: :ok
  defp require_user(%Scope{}), do: {:error, :forbidden}

  defp read_snapshot(read) do
    if Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      # The Sandbox checkout already owns the test transaction.
      read.()
    else
      Repo.transact(fn ->
        Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
        read.()
      end)
    end
  end

  defp page(args, cursor), do: %{"limit" => Map.get(args, "limit", 50), "after" => args[cursor]}

  defp ask_page(scope, order_id, page) do
    with {:ok, page} <- Work.list_addressed_open_asks(scope, order_id, page) do
      {:ok, %{page | data: Enum.map(page.data, &ask_entry/1)}}
    end
  end

  defp approval_entry(request) do
    request
    |> Map.delete(:id)
    |> Map.merge(%{
      approval_request_id: request.id,
      work_item_id: to_string(request.work_item_id),
      raised_at: DateTime.to_iso8601(request.raised_at)
    })
  end

  defp ask_entry(ask) do
    ask = WorkJson.ask(ask)

    ask
    |> Map.drop([:id, :item_id])
    |> Map.merge(%{ask_id: ask.id, work_item_id: ask.item_id})
  end

  defp root_cue(scope, order) do
    root = %{id: order.root_item_id, parent_id: nil}

    with true <- Bodyguard.permit?(Work, :change_budget, scope, root),
         kind when not is_nil(kind) <- @root_cues[order.state] do
      cue_for(kind, order)
    else
      _ -> nil
    end
  end

  defp cue_for("push_back", order) do
    detail = Work.root_push_back(order.work_order_id) || %{}

    %{
      kind: "push_back",
      work_item_id: order.root_item_id,
      reasons: detail[:reasons],
      round: detail[:round] || order.push_back_count,
      rounds: detail[:rounds]
    }
  end

  defp cue_for(kind, order), do: %{kind: kind, work_item_id: order.root_item_id}
end
