defmodule Matara.Work.UseCases.Items do
  import Ecto.Query
  import Matara.Input, only: [invalid_input: 2, parse_input: 2, parse_input: 3]
  import Matara.Revisions, only: [get_revision: 2]
  import Matara.Work.Item, only: [is_customer: 2, is_supplier: 2]
  import Matara.Work.Queries.Items, only: [fetch_visible_item: 2]
  import Matara.Work.Transaction, only: [run_on_item: 4, run_on_item: 5]
  import Matara.Work.Tree, only: [check_budget: 4, check_budget: 5]

  alias Matara.{Floors, Input, Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Revisions.Station

  alias Matara.Work.{
    Access,
    Ask,
    Attachments,
    Item,
    Rejection,
    Repository,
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
  @supplier_actions ~w(commit push_back return_result)
  @child_actions ~w(amend accept reject cancel change_budget retry)
  @customer_actions ["change_profile" | @child_actions]
  @required_text %{
    "commit" => {"understanding", "understanding must not be empty"},
    "push_back" => {"reasons", "reasons must not be empty"},
    "amend" => {"reply", "reply must not be empty"},
    "reject" => {"reason", "reason must say what the supplier should change"}
  }
  @long {:nonempty_string, 100_000}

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
    run_on_item(scope, parent_id, "created", fn scope, order, parent ->
      with :ok <- authorize(scope, :create_child, parent),
           :ok <- Access.runner_command_allowed(scope, parent),
           :ok <-
             Item.require_state(parent, "create_work_item", ~w(in_handoff pushed_back in_work)),
           {:ok, target} <- child_target(attrs),
           {:ok, station_id} <-
             Revisions.find_station_id_for_handoff(
               order.revision_id,
               parent.station_id,
               target
             ),
           {:ok, %{floor_id: floor_id}} <- get_revision(scope, order.revision_id),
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
    with {:ok, {item, _empty}} <- return_result(scope, item_id, attrs), do: {:ok, item}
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
      with :ok <- validate(action, attrs) do
        run_on_item(
          scope,
          item_id,
          event,
          access(action),
          &apply_action(&1, &2, &3, action, attrs)
        )
      end
    else
      {:error, :conflict}
    end
  end

  def return_result(scope, attrs), do: return_result(scope, scope.subject_id, attrs)

  def report_spend(scope, item_id, attrs) do
    run_on_item(scope, item_id, "spend_reported", fn scope, order, item ->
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
    do: invalid_input(:supplier, "give either supplier or supplying_station_id")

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

  defp access(action) when action in @child_actions, do: :child
  defp access(_action), do: :own

  defp validate(action, attrs) when is_map(attrs) do
    case @required_text[action] do
      {field, message} ->
        case Map.get(attrs, field) do
          nil -> rule(message)
          text when is_binary(text) -> if String.trim(text) == "", do: rule(message), else: :ok
          _ -> :ok
        end

      nil ->
        :ok
    end
  end

  defp validate(_action, _attrs), do: invalid_input(:request, "must be an object")

  defp apply_action(scope, order, item, action, attrs) do
    with :ok <- available(scope, item, action), do: transition(scope, order, item, action, attrs)
  end

  defp return_result(scope, id, attrs) do
    with :ok <- validate("return", attrs),
         {:ok, item} <- Queries.Items.fetch_visible_item(scope, id),
         :ok <- available(scope, item, "return_result"),
         {:ok, order} <- Queries.Orders.fetch_visible_order(scope, item.order_id),
         {:ok, %{result: result}} <- parse_input(attrs, result: @long),
         entries = Map.get(attrs, "attachments", []),
         {:ok, floor_id, _attachments} <- return_attachments(scope, order, entries) do
      repositories = deliverables(order, item)

      Repository.with_bundles(repositories, floor_id, fn batch, empty ->
        with {:ok, returned} <-
               commit_return(scope, item, result, entries, repositories, batch),
             do: {:ok, {returned, empty}}
      end)
    end
  end

  defp commit_return(scope, observed, result, entries, repositories, batch) do
    run_on_item(scope, observed.id, "returned", fn scope, order, item ->
      with :ok <- available(scope, item, "return_result"),
           true <- item.attempt == observed.attempt || {:error, :conflict},
           {:ok, floor_id, attachments} <- return_attachments(scope, order, entries),
           true <- deliverables(order, item) == repositories || {:error, :conflict},
           {:ok, bundles} <- Floors.record_files(floor_id, batch) do
        bundle_attachments =
          for {%{name: name}, file} <- bundles do
            %{"label" => name <> ".bundle", "file_sha256" => file.sha256}
          end

        attachments = attachments ++ bundle_attachments

        changes = %{
          state: "in_review",
          result: result,
          returned_attachments: attachments,
          returned_attempt: item.attempt
        }

        data =
          floor_id
          |> Attachments.history_detail(attachments)
          |> Map.merge(%{result: result, target_station_id: item.customer_station_id})

        update(order, item, changes, data)
      end
    end)
  end

  defp available(scope, item, action) do
    with :ok <- authorize(scope, action, item),
         :ok <- Access.runner_command_allowed(scope, item),
         do: Item.check_state(item, action)
  end

  defp return_attachments(scope, order, entries) do
    with {:ok, %{floor_id: floor_id}} <- get_revision(scope, order.revision_id),
         {:ok, attachments} <- Attachments.validate(scope, floor_id, entries) do
      {:ok, floor_id, attachments}
    end
  end

  defp deliverables(%{root_item_id: id} = order, %{id: id}),
    do: Repository.deliverables(order.id)

  defp deliverables(_order, _item), do: []

  defp transition(_scope, order, %{state: "in_handoff"} = item, "commit", attrs) do
    with {:ok, %{understanding: understanding}} <- parse_input(attrs, understanding: @long) do
      updated = %{item | state: "in_work", commitment: understanding}

      check_budget(order, item, updated, %{
        understanding: understanding,
        target_station_id: item.customer_station_id
      })
    end
  end

  defp transition(scope, order, %{state: "in_handoff"} = item, "push_back", attrs) do
    with {:ok, revision} <- get_revision(scope, order.revision_id),
         :ok <- check_rounds(item, revision.handoff_rounds),
         {:ok, %{reasons: reasons}} <- parse_input(attrs, reasons: @long) do
      round = item.push_back_count + 1
      changes = %{state: "pushed_back", push_back_count: round}

      {:ok, order, value, changed, data} =
        update(order, item, changes, %{
          reasons: reasons,
          round: round,
          rounds: revision.handoff_rounds,
          target_station_id: item.customer_station_id
        })

      {:ok, order, Map.put(value, :handoff_rounds, revision.handoff_rounds), changed, data}
    end
  end

  defp transition(_scope, order, item, "amend", attrs)
       when item.state in ["pushed_back", "in_work", "paused"] do
    fields = [
      reply: @long,
      title: {:nonempty_string, 1_000},
      request: @long,
      acceptance: {:string, 100_000}
    ]

    with {:ok, values} <- parse_input(attrs, fields, [:title, :request, :acceptance]) do
      edits =
        values
        |> Map.delete(:reply)
        |> Map.reject(fn {field, value} -> is_nil(value) or Map.fetch!(item, field) == value end)

      rounds_reset = item.state != "pushed_back"
      changes = Map.put(edits, :state, "in_handoff")

      changes =
        if rounds_reset,
          do: Map.merge(changes, %{push_back_count: 0, commitment: nil}),
          else: changes

      history =
        Map.new(edits, fn {field, value} ->
          {field, %{old: Map.fetch!(item, field), new: value}}
        end)

      update(order, item, changes, %{
        reply: values.reply,
        changes: history,
        rounds_reset: rounds_reset,
        explicit_act: true,
        target_station_id: item.station_id
      })
    end
  end

  defp transition(_scope, order, item, "accept", _attrs) do
    updated = %{item | state: "accepted"}
    events = Ask.close_open(updated, "accepted")
    {:ok, order, value, changed, data} = Transaction.update_item(order, item, updated, %{})
    {:ok, order, value, changed, data, events}
  end

  defp transition(scope, order, item, "reject", attrs) do
    with {:ok, %{reason: reason}} <- parse_input(attrs, reason: @long),
         {:ok, _rejection} <- insert_rejection(scope, item, reason) do
      updated = %{item | state: "in_work", attempt: item.attempt + 1}

      data = %{
        reason: reason,
        rejected_attempt: item.attempt,
        new_attempt: updated.attempt,
        attempt: item.attempt,
        explicit_act: true,
        target_station_id: item.station_id
      }

      check_budget(order, item, updated, data)
    end
  end

  defp transition(_scope, order, item, "cancel", attrs) do
    with {:ok, values} <- parse_input(attrs, [reason: {:string, 100_000}], [:reason]) do
      Tree.cancel(order, item, %{reason: optional_reason(values), cancelled_with: item.id})
    end
  end

  defp transition(scope, order, item, "change_budget", attrs) do
    max = Input.max_bigint()

    with {:ok, %{delta_nano: delta}} <- parse_input(attrs, delta_nano: (-max - 1)..max),
         :ok <- authorize_delta(scope, delta),
         budget = item.budget_nano + delta,
         :ok <- Tree.check_budget_increase(item, delta),
         :ok <- validate_budget(delta, budget) do
      data = %{delta_nano: delta, old_nano: item.budget_nano, new_nano: budget}
      check_budget(order, item, %{item | budget_nano: budget}, data, resume: true)
    end
  end

  defp transition(_scope, order, item, "change_profile", attrs) do
    with {:ok, %{profile: name}} <- parse_input(attrs, profile: {:nonempty_string, 64}),
         {:ok, profile} <- Revisions.select_profile(order.revision_id, item.station_id, name) do
      update(order, item, %{profile: profile}, %{
        old: item.profile,
        new: profile,
        target_station_id: item.station_id
      })
    end
  end

  defp transition(_scope, order, item, "retry", attrs) when not is_nil(item.held_kind) do
    with {:ok, values} <- parse_input(attrs, [reason: {:string, 100_000}], [:reason]) do
      data = %{
        held: item.held_kind,
        held_detail: item.held_detail,
        reason: optional_reason(values),
        explicit_act: true,
        target_station_id: item.station_id
      }

      {:ok, order, Item.project(item), [item], data}
    end
  end

  defp transition(_scope, _order, item, "retry", _attrs),
    do: Item.state_rule(item, "You can only retry a held Work Item.")

  defp transition(_scope, _order, item, action, _attrs),
    do: Item.state_rule(item, "There is no #{action} transition from this state.")

  defp validate_budget(delta, budget) do
    if delta != 0 and budget in 1..Input.max_bigint(),
      do: :ok,
      else: invalid_input(:delta_nano, "must change the budget to a positive 64-bit value")
  end

  defp authorize_delta(%{kind: :runner}, delta) when delta <= 0,
    do: rule("A Station can only add budget to a child item.")

  defp authorize_delta(_scope, _delta), do: :ok

  defp check_rounds(item, rounds) when item.push_back_count < rounds, do: :ok

  defp check_rounds(item, rounds) do
    rule(
      "You have used all #{rounds} rounds of push back on Work Item #{item.id}. Disagree and commit with commit_work_item."
    )
  end

  defp optional_reason(%{reason: reason}) when is_binary(reason) do
    case String.trim(reason) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp optional_reason(_values), do: nil

  defp insert_rejection(scope, item, reason) do
    rejection = %Rejection{item_id: item.id, attempt: item.attempt, reason: reason}

    case scope do
      %{kind: :runner, station_id: id} -> Repo.insert(%{rejection | station_id: id})
      %{kind: :person, subject_id: id} -> Repo.insert(%{rejection | person_id: id})
    end
  end

  defp update(order, item, changes, attrs) do
    updated = struct!(item, changes)
    Transaction.update_item(order, item, updated, attrs)
  end

  defp rule(message), do: {:error, {:rule, message}}

  defp authorize(scope, :list_children, item) when is_supplier(scope, item), do: :ok
  defp authorize(%Scope{kind: kind}, :list_children, _item) when kind != :runner, do: :ok
  defp authorize(scope, :budget, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :create_child, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :report_spend, item) when is_supplier(scope, item), do: :ok

  defp authorize(scope, action, item)
       when action in @supplier_actions and is_supplier(scope, item),
       do: :ok

  defp authorize(_scope, action, _item) when action in @supplier_actions, do: {:error, :forbidden}

  defp authorize(%Scope{kind: :person, role: :owner}, "retry", %{held_kind: kind})
       when not is_nil(kind),
       do: :ok

  defp authorize(scope, action, item)
       when action in @customer_actions and is_customer(scope, item),
       do: :ok

  defp authorize(_scope, action, _item) when action in @customer_actions, do: {:error, :forbidden}
  defp authorize(_scope, action, _item) when is_binary(action), do: {:error, :conflict}
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
