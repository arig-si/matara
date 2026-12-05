defmodule MataraWeb.CustomerMcp.Snapshot do
  @moduledoc false

  import Ecto.Query

  alias Matara.{CrossContext, Repo, Work}
  alias Matara.Access.Scope
  alias Matara.History.Event
  alias Matara.Page
  alias Matara.Work.{Approvals, Ask}
  alias MataraWeb.CustomerMcp.Trouble

  @root_cues %{"in_review" => "review", "pushed_back" => "push_back", "paused" => "budget"}
  @ask_fields ~w(id item_id asking_station_id text wait regarding_id state asked_to_kind asked_to_id)a

  def get(scope, %{"work_order_id" => id} = args) do
    read_snapshot(fn ->
      with {:ok, scope} <- refresh_scope(scope),
           :ok <- require_person(scope),
           {:ok, order} <- Work.get_order_snapshot(scope, id),
           {:ok, asks} <- ask_page(scope, order.id, page(args, "asks_after")),
           {:ok, approvals} <-
             Approvals.list_approval_signals(scope, order.id, page(args, "approvals_after")),
           {:ok, trouble} <- Trouble.page(scope, order.id, page(args, "trouble_after")) do
        {:ok,
         order
         |> Map.drop([:id, :push_back_count])
         |> Map.merge(%{
           work_order_id: order.id,
           created_at: if(order.created_at, do: DateTime.to_iso8601(order.created_at)),
           due_on: if(order.due_on, do: Date.to_iso8601(order.due_on)),
           needs_you: %{
             root: root_cue(scope, order),
             asks: asks,
             approval_requests: approvals
           },
           trouble: trouble
         })}
      end
    end)
  end

  defp refresh_scope(scope) do
    case CrossContext.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, :not_found} -> {:error, :unauthenticated}
    end
  end

  defp require_person(%Scope{kind: :person}), do: :ok
  defp require_person(%Scope{}), do: {:error, :forbidden}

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
    with {:ok, query} <-
           Ask.filter(scope, order_id, %{"state" => "open", "addressed_to" => "me"}) do
      query
      |> select([ask], map(ask, ^@ask_fields))
      |> Page.paginate(:id, page, fn ask ->
        ask
        |> Map.drop([:id, :item_id, :asked_to_kind, :asked_to_id])
        |> Map.merge(%{
          ask_id: ask.id,
          work_item_id: ask.item_id,
          asked_to: Ask.recipient(ask)
        })
      end)
    end
  end

  defp root_cue(scope, order) do
    with true <- Scope.member?(scope),
         kind when not is_nil(kind) <- @root_cues[order.state] do
      cue_for(kind, order)
    else
      _ -> nil
    end
  end

  defp cue_for("push_back", order) do
    detail =
      Repo.one(
        from event in Event,
          where:
            event.order_id == ^order.id and event.item_id == ^order.root_item_id and
              event.kind == "pushed_back",
          order_by: [desc: event.seq],
          limit: 1,
          select: event.detail
      ) || %{}

    %{
      kind: "push_back",
      work_item_id: order.root_item_id,
      reasons: detail["reasons"],
      round: detail["round"] || order.push_back_count,
      rounds: detail["rounds"]
    }
  end

  defp cue_for(kind, order), do: %{kind: kind, work_item_id: order.root_item_id}
end
