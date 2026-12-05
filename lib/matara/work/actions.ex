defmodule Matara.Work.Actions do
  @moduledoc false

  alias Matara.{Floors, Repo, Revisions}

  alias Matara.Access.Scope
  alias Matara.Input
  import Matara.Input, only: [parse_input: 2, parse_input: 3]
  import Matara.Work.Item, only: [is_customer: 2, is_supplier: 2]

  alias Matara.Work.{
    Access,
    Attachments,
    Item,
    Ask,
    Rejection,
    Repository,
    Queries,
    Transaction,
    Tree
  }

  @supplier_actions ~w(commit push_back return_result)
  @child_actions ~w(amend accept reject cancel change_budget retry)
  @customer_actions ["change_profile" | @child_actions]
  @final_states Item.final_states()
  @open_states ~w(in_handoff pushed_back in_work paused in_review)
  @required_text %{
    "commit" => {"understanding", "understanding must not be empty"},
    "push_back" => {"reasons", "reasons must not be empty"},
    "amend" => {"reply", "reply must not be empty"},
    "reject" => {"reason", "reason must say what the supplier should change"}
  }
  @long {:nonempty_string, 100_000}

  def access(action) when action in @child_actions, do: :child
  def access(_action), do: :own

  def validate(action, attrs) when is_map(attrs) do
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

  def validate(_action, _attrs), do: Input.invalid_input(:request, "must be an object")

  def apply(scope, order, item, action, attrs) do
    with :ok <- available(scope, item, action), do: transition(scope, order, item, action, attrs)
  end

  def return_result(scope, id, attrs) do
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
    Transaction.item(scope, observed.id, "returned", fn scope, order, item ->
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
    with :ok <- authorize(scope, item, action),
         :ok <- Access.runner_command_allowed(scope, item),
         do: check_state(item, action)
  end

  defp return_attachments(scope, order, entries) do
    with {:ok, %{floor_id: floor_id}} <- Revisions.get_revision(scope, order.revision_id),
         {:ok, attachments} <- Attachments.validate(scope, floor_id, entries) do
      {:ok, floor_id, attachments}
    end
  end

  defp deliverables(%{root_item_id: id} = order, %{id: id}),
    do: Repository.deliverables(order.id)

  defp deliverables(_order, _item), do: []

  defp authorize(scope, item, action)
       when action in @supplier_actions and is_supplier(scope, item),
       do: :ok

  defp authorize(_scope, _item, action) when action in @supplier_actions, do: {:error, :forbidden}

  defp authorize(%Scope{kind: :person, role: :owner}, %{held_kind: kind}, "retry")
       when not is_nil(kind),
       do: :ok

  defp authorize(scope, item, action)
       when action in @customer_actions and is_customer(scope, item),
       do: :ok

  defp authorize(_scope, _item, action) when action in @customer_actions, do: {:error, :forbidden}

  defp authorize(_scope, _item, _action), do: {:error, :conflict}

  defp check_state(%{state: "pushed_back", id: id}, action)
       when action in ~w(commit push_back) do
    rule(
      "Your push back on Work Item #{id} is still waiting for your customer's reply. End your turn. The reply arrives in your inbox."
    )
  end

  defp check_state(%{state: state, id: id}, action)
       when action in ~w(commit push_back) and state != "in_handoff" do
    verb = if action == "commit", do: "commit", else: "push back"
    rule("You can only #{verb} on Work Item #{id} during handoff, and it is currently #{state}.")
  end

  defp check_state(%{state: "in_handoff", id: id}, "amend") do
    rule(
      "Work Item #{id} is in handoff and has no push back waiting for your reply. Wait for its supplier to commit or push back, or send it an Ask."
    )
  end

  defp check_state(%{state: "in_review", id: id}, "amend") do
    rule(
      "Work Item #{id} has returned its result. Use accept(item_id) or reject(item_id, reason)."
    )
  end

  defp check_state(%{state: state, id: id}, action)
       when action in ~w(amend cancel retry) and state in @final_states do
    verb = %{"amend" => "amended", "cancel" => "cancelled", "retry" => "retried"}[action]
    rule("Work Item #{id} can no longer be #{verb} because it is #{state}.")
  end

  defp check_state(item, action) when action in ~w(accept reject),
    do: require_state(item, action, ["in_review"])

  defp check_state(item, "retry"), do: require_state(item, "retry", ~w(in_handoff in_work))
  defp check_state(item, "return_result"), do: require_state(item, "return_result", ["in_work"])
  defp check_state(item, "change_budget"), do: require_open_state(item, "add_budget")
  defp check_state(item, "change_profile"), do: require_open_state(item, "change the profile")
  defp check_state(%{state: state}, _action) when state in @final_states, do: {:error, :conflict}
  defp check_state(_item, _action), do: :ok

  def require_open_state(item, action, allow_paused? \\ true) do
    allowed = if allow_paused?, do: @open_states, else: List.delete(@open_states, "paused")
    if Item.final?(item), do: require_state(item, action, allowed), else: :ok
  end

  def require_state(item, action, allowed) do
    if item.state in allowed do
      :ok
    else
      states = Enum.join(allowed, " or ")
      state_rule(item, "You can only #{action} while it is #{states}.")
    end
  end

  defp state_rule(item, requirement),
    do: rule("Work Item #{item.id} is #{item.state}. #{requirement}")

  defp transition(_scope, order, %{state: "in_handoff"} = item, "commit", attrs) do
    with {:ok, %{understanding: understanding}} <- parse_input(attrs, understanding: @long) do
      updated = %{item | state: "in_work", commitment: understanding}

      Tree.check_budget(order, item, updated, %{
        understanding: understanding,
        target_station_id: item.customer_station_id
      })
    end
  end

  defp transition(scope, order, %{state: "in_handoff"} = item, "push_back", attrs) do
    with {:ok, revision} <- Revisions.get_revision(scope, order.revision_id),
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

      Tree.check_budget(order, item, updated, data)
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
      Tree.check_budget(order, item, %{item | budget_nano: budget}, data, resume: true)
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
    do: state_rule(item, "You can only retry a held Work Item.")

  defp transition(_scope, _order, item, action, _attrs),
    do: state_rule(item, "There is no #{action} transition from this state.")

  defp validate_budget(delta, budget) do
    if delta != 0 and budget in 1..Input.max_bigint(),
      do: :ok,
      else: Input.invalid_input(:delta_nano, "must change the budget to a positive 64-bit value")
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
end
