defmodule Matara.WorkFixtures do
  @moduledoc false

  import Matara.FloorsFixtures, only: [unique_floor_name: 1]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Projections
  alias Matara.Work.Views.Ask
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.WorkOrder
  alias Matara.WorkSubscribers

  def floor_fixture(name \\ unique_floor_name("Deliveries")) do
    owner = :owner |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => name})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    {:ok, _} = ByID.create_station(owner, revision, %{"group_id" => group.id, "name" => "lead"})
    floor
  end

  def assigned_work_order(_context) do
    owner = :owner |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
    member = :member |> AcceptanceFixtures.user() |> Accounts.scope_for_user()

    {:ok, work_order, _version} =
      submit_work_order(member, %{
        "floor_id" => floor_fixture().id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(work_order.root_work_item_id)

    %{
      owner: owner,
      member: member,
      work_order: work_order,
      root: root,
      supplier: worker_scope(root),
      subscribers: WorkSubscribers.all()
    }
  end

  def submit_work_order(scope, attrs, opts \\ []) do
    with {:ok, _work_order, _version} = submitted <-
           Work.submit_work_order(scope, attrs, opts) do
      :ok = EventStore.run_in_sandbox(Projections.WorkOrders.projection())
      projected(submitted)
    end
  end

  for command <- ~w(commit_work_item push_back_work_item amend_work_item return_work_item
        accept_work_item reject_work_item cancel_work_item create_child_work_item report_spend
        change_budget)a do
    def unquote(command)(scope, work_item_id, attrs, opts \\ []),
      do: projected(apply(Work, unquote(command), [scope, work_item_id, attrs, opts]))
  end

  def act(scope, work_item_id, action, attrs) do
    with {:ok, _work_order, _version} <- projected(Work.act(scope, work_item_id, action, attrs)),
         do: Work.acted_work_item(work_item_id)
  end

  def create_child(scope, parent_id, attrs) do
    id = to_string(Ids.new_work_item_id())

    with {:ok, _work_order, _version} <-
           create_child_work_item(scope, parent_id, Map.put(attrs, "id", id)),
         do: Work.acted_work_item(id)
  end

  def projected(result) do
    :ok = EventStore.run_in_sandbox(Projections.WorkItems.projection())
    result
  end

  def work_order_fixture(submitter) do
    {:ok, work_order, _version} =
      submit_work_order(submitter, %{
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
      {:ok, read_ask(id)}
    end
  end

  def post_answer(scope, ask_id, attrs) do
    with {:ok, _work_order, _version} <- answer_ask(scope, ask_id, attrs),
         do: {:ok, read_ask(ask_id)}
  end

  def answer_ask(scope, ask_id, attrs) do
    with {:ok, _work_order, _version} = answered <- Work.answer_ask(scope, ask_id, attrs) do
      project_asks()
      answered
    end
  end

  def project_asks do
    :ok = EventStore.run_in_sandbox(Projections.Asks.projection())
  end

  def worker_scope(work_item_id), do: assign(runner_scope(work_item_id, work_item_id))

  def mint_worker_token(work_item_id) do
    worker_scope(work_item_id)
    Runtime.mint_runner_token(%Scope{kind: :runtime}, work_item_id, %{"run" => 1})
  end

  def stored_events(work_order) do
    work_order
    |> decoded_events()
    |> Enum.reject(&match?(%WorkItemWorkerAssigned{}, &1))
  end

  def stored_work_order(work_order),
    do:
      work_order |> decoded_events() |> Enum.reduce(%WorkOrder{}, &WorkOrder.apply_event(&2, &1))

  def stranger_scope(work_item_id), do: runner_scope(work_item_id, Ids.new_work_item_id())

  def record_run(work_item_id, run \\ 1) do
    item = Repo.get!(WorkItem, work_item_id)

    Repo.insert!(%CurrentRun{id: item.id, work_order_id: item.work_order_id, run: run},
      on_conflict: :nothing
    )
  end

  defp read_ask(id),
    do: Ask |> Repo.get!(id) |> Repo.preload([:text, :answer_text]) |> Ask.derive()

  defp decoded_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    Enum.map(recorded, &Codec.decode/1)
  end

  defp assign(scope) do
    {:ok, worker} = Principal.dump(scope.principal)

    {:ok, _work_order, _version} =
      projected(Work.assign_worker(%Scope{kind: :runtime}, scope.subject_id, worker))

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
