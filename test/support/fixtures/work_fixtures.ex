defmodule Matara.WorkFixtures do
  @moduledoc false

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work
  alias Matara.Work.Ids
  alias Matara.Work.Projections
  alias Matara.Work.Views.Ask
  alias Matara.Work.Views.WorkItem
  alias Matara.WorkSubscribers

  def floor_fixture(name \\ "Deliveries") do
    owner = :owner |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => name})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    {:ok, _} = ByID.create_station(owner, revision, %{"group_id" => group.id, "name" => "lead"})
    floor
  end

  def work_order_fixture(submitter) do
    {:ok, work_order, _version} =
      Work.submit_work_order(submitter, %{
        "floor_id" => floor_fixture().id,
        "title" => "Delivery",
        "request" => "Prepare the delivery.",
        "budget_nano" => 100
      })

    %{id: to_string(work_order.id), root_item_id: to_string(work_order.root_work_item_id)}
  end

  def ask_fixture(work_order) do
    item_id = work_order.root_item_id
    {:ok, ask} = post_ask(worker_scope(item_id), item_id, %{"text" => "Which release?"})
    to_string(ask.id)
  end

  def post_ask(scope, work_item_id, attrs) do
    id = Ids.new_ask_id()

    with {:ok, _work_order, _version} <-
           Work.post_ask(scope, work_item_id, Map.put(attrs, "id", to_string(id))) do
      project_asks()
      {:ok, Repo.get!(Ask, id)}
    end
  end

  def answer_ask(scope, ask_id, attrs) do
    with {:ok, _work_order, _version} = answered <- Work.answer_ask(scope, ask_id, attrs) do
      project_asks()
      answered
    end
  end

  def project_asks do
    [Projections.Asks.projection()] |> WorkSubscribers.start() |> WorkSubscribers.settle()
  end

  def worker_scope(work_item_id), do: assign(runner_scope(work_item_id, work_item_id))

  def mint_worker_token(work_item_id) do
    worker_scope(work_item_id)
    Runtime.mint_runner_token(%Scope{kind: :runtime}, work_item_id, %{"run" => 1})
  end

  def stranger_scope(work_item_id), do: runner_scope(work_item_id, Ids.new_work_item_id())

  def record_run(work_item_id, run \\ 1) do
    item = Repo.get!(WorkItem, work_item_id)

    Repo.insert!(%CurrentRun{id: item.id, work_order_id: item.work_order_id, run: run},
      on_conflict: :nothing
    )
  end

  defp assign(scope) do
    {:ok, worker} = Principal.dump(scope.principal)

    {:ok, _work_order, _version} =
      Work.assign_worker(%Scope{kind: :runtime}, scope.subject_id, worker)

    scope
  end

  defp runner_scope(work_item_id, runner_of) do
    %Scope{
      kind: :runner,
      subject_id: to_string(work_item_id),
      principal: %Principal{kind: "runner", id: to_string(runner_of)}
    }
  end
end
