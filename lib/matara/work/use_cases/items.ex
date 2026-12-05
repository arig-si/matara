defmodule Matara.Work.UseCases.Items do
  import Ecto.Query
  import Matara.Input, only: [parse_input: 2]
  import Matara.Work.Item, only: [is_supplier: 2]
  import Matara.Work.Queries.Items, only: [fetch_visible_item: 2]

  alias Matara.{Input, Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Revisions.Station

  alias Matara.Work.{
    Access,
    Actions,
    Attachments,
    Item,
    SpendReport,
    Queries,
    Transaction,
    Tree,
    UseCases,
    Wanted
  }

  @item_fields [
    title: {:nonempty_string, 1_000},
    request: {:nonempty_string, 100_000},
    acceptance: {:string, 100_000},
    profile: :string,
    budget_nano: :positive
  ]
  @optional_item_fields [:acceptance, :profile]

  def list_items(scope, order_id, page) do
    with {:ok, order} <- Queries.Orders.fetch_visible_order(scope, order_id) do
      last_state_change =
        from e in Matara.History.Event,
          where: e.item_id == parent_as(:item).id and not is_nil(e.to_state),
          where: is_nil(e.from_state) or e.from_state != e.to_state,
          order_by: [desc: e.seq],
          limit: 1,
          select: e.at

      from(i in Queries.Items.visible_items(scope),
        as: :item,
        where: i.order_id == ^order.id,
        select_merge: %{
          created_at: type(fragment("uuid_extract_timestamp(?)", i.id), :utc_datetime_usec),
          state_changed_at: subquery(last_state_change)
        }
      )
      |> Page.paginate(:id, page, fn item ->
        Map.merge(
          Item.project_for_viewer(item, scope),
          Map.take(item, [:created_at, :state_changed_at])
        )
      end)
    end
  end

  def list_children(scope, parent_id, page) do
    with {:ok, parent} <- fetch_visible_item(scope, parent_id),
         :ok <- authorize(scope, :list_children, parent) do
      fields = [:id, :parent_id, :station_id, :title, :state, :budget_nano, :spent_nano]
      parent.id |> Tree.children() |> Page.paginate(:id, page, &Map.take(&1, fields))
    end
  end

  def budget(scope, item_id) do
    with {:ok, item} <- fetch_visible_item(scope, item_id),
         :ok <- authorize(scope, :budget, item) do
      children =
        from(child in Tree.children(item.id),
          join: station in Station,
          on: station.id == child.station_id,
          order_by: child.id,
          select: %{
            id: child.id,
            title: child.title,
            budget_nano: child.budget_nano,
            spent_nano: child.spent_nano,
            state: child.state,
            supplier: station.name
          }
        )

      {:ok, Map.put(Tree.allocation(item), :children, Repo.all(children))}
    end
  end

  def get_item(scope, item_id) do
    with {:ok, item} <- fetch_visible_item(scope, item_id) do
      detail = Map.put(Item.project_for_viewer(item, scope), :request, item.request)

      detail =
        if scope.kind == :runner, do: Map.merge(detail, Tree.allocation(item)), else: detail

      {:ok, detail}
    end
  end

  def create_child(scope, parent_id, attrs) do
    Transaction.item(scope, parent_id, "created", fn scope, order, parent ->
      with :ok <- authorize(scope, :create_child, parent),
           :ok <- Access.runner_command_allowed(scope, parent),
           :ok <-
             Actions.require_state(parent, "create_work_item", ~w(in_handoff pushed_back in_work)),
           {:ok, target} <- child_target(attrs),
           {:ok, station_id} <-
             Revisions.find_station_id_for_handoff(
               order.revision_id,
               parent.station_id,
               target
             ),
           {:ok, %{floor_id: floor_id}} <- Revisions.get_revision(scope, order.revision_id),
           {:ok, values} <- item_attrs(scope, attrs, order.revision_id, floor_id, station_id),
           :ok <- Tree.check_unallocated(parent, values.budget_nano),
           {:ok, child} <- insert_item(order, parent, values) do
        data = %{
          parent_title: parent.title,
          budget_nano: child.budget_nano,
          profile: child.profile,
          to_state: child.state,
          target_station_id: child.station_id
        }

        data = Map.merge(data, Attachments.history_detail(floor_id, child.attachments))
        {:ok, order, Item.project(child), [child], data}
      end
    end)
  end

  def act(scope, item_id, "return", attrs) do
    with {:ok, {item, _empty}} <- Actions.return_result(scope, item_id, attrs), do: {:ok, item}
  end

  def act(scope, item_id, action, attrs) do
    event =
      case action do
        "change_budget" -> "budget_changed"
        "change_profile" -> "profile_changed"
        "commit" -> "committed"
        "push_back" -> "pushed_back"
        "amend" -> "amended"
        "accept" -> "accepted"
        "reject" -> "rejected"
        "cancel" -> "cancelled"
        "retry" -> "retried"
        _ -> nil
      end

    if event do
      with :ok <- Actions.validate(action, attrs) do
        Transaction.item(
          scope,
          item_id,
          event,
          Actions.access(action),
          &Actions.apply(&1, &2, &3, action, attrs)
        )
      end
    else
      {:error, :conflict}
    end
  end

  def return_result(scope, attrs), do: Actions.return_result(scope, scope.subject_id, attrs)

  def report_spend(scope, item_id, attrs) do
    Transaction.item(scope, item_id, "spend_reported", fn scope, order, item ->
      with :ok <- authorize(scope, :report_spend, item),
           {:ok, %{amount_nano: amount}} <- parse_input(attrs, amount_nano: :integer) do
        item = UseCases.Runs.save_parked(item, nil)

        if amount == 0 do
          {:ok, order, SpendReport.receipt(item, nil), [], %{}}
        else
          Tree.report_spend(order, item, SpendReport.new(item, amount, attrs))
        end
      end
    end)
  end

  defp child_target(%{"supplier" => _name, "supplying_station_id" => _id}),
    do: Input.invalid_input(:supplier, "give either supplier or supplying_station_id")

  defp child_target(%{"supplier" => _name} = attrs) do
    with {:ok, %{supplier: name}} <- parse_input(attrs, supplier: {:nonempty_string, 64}),
         do: {:ok, {:name, name}}
  end

  defp child_target(attrs) do
    with {:ok, %{supplying_station_id: id}} <- parse_input(attrs, supplying_station_id: :id),
         do: {:ok, {:id, id}}
  end

  def item_attrs(scope, attrs, revision_id, floor_id, station_id) do
    with {:ok, values} <- Input.parse_input(attrs, @item_fields, @optional_item_fields),
         {:ok, profile} <- Revisions.select_profile(revision_id, station_id, values[:profile]),
         {:ok, attachments} <-
           Attachments.validate(scope, floor_id, Map.get(attrs, "attachments", [])) do
      {:ok,
       Map.merge(values, %{station_id: station_id, profile: profile, attachments: attachments})}
    end
  end

  def insert_item(order, parent, values) do
    item = %Item{
      order_id: order.id,
      wanted: Wanted.initial(),
      parent_id: parent && parent.id,
      customer_station_id: parent && parent.station_id
    }

    Repo.insert(struct!(item, values))
  end

  defp authorize(scope, :list_children, item) when is_supplier(scope, item), do: :ok
  defp authorize(%Scope{kind: kind}, :list_children, _item) when kind != :runner, do: :ok
  defp authorize(scope, :budget, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :create_child, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :report_spend, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
