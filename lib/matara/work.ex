defmodule Matara.Work do
  @moduledoc "Work Orders, their item trees, and the commands that change them."

  import Ecto.Query
  alias Matara.{Extensions, Floors, Inbox, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Extensions.Extension
  alias Matara.Floors.Floor
  alias Matara.Revisions.{Revision, Station}
  alias Matara.History.Event

  alias Matara.Work.{
    Access,
    Actions,
    ApprovalRequest,
    Approvals,
    Ask,
    Attachments,
    GitStorage,
    Input,
    Item,
    Order,
    Page,
    Repository,
    Run,
    SpendReport,
    Transaction,
    Tree,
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
  @owner_fields [customer_id: :id, due_on: :iso_date]
  @owner_keys Keyword.keys(@owner_fields)

  def list_orders(scope, page) do
    with {:ok, filters} <-
           Input.parse(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]) do
      query = with_root(Access.orders(scope))

      query =
        if floor = filters[:floor_id],
          do: where(query, [_, _, r], r.floor_id == ^floor),
          else: query

      direction = if filters[:order] == "desc", do: :desc, else: :asc
      Page.list(query, :id, page, &Function.identity/1, :id, direction)
    end
  end

  @doc false
  def list_screen_orders(%Scope{kind: :person} = scope, limit) do
    {rows, rest} =
      scope
      |> orders_screen_query()
      |> limit(^(limit + 1))
      |> Repo.all()
      |> Enum.split(limit)

    {:ok, %{data: rows, more?: rest != []}}
  end

  defp orders_screen_query(scope) do
    terminal = ~w(accepted cancelled)
    awaiting_customer = ~w(in_review pushed_back)
    member? = Scope.member?(scope)

    transition =
      from e in Event,
        where: e.item_id == parent_as(:root).id and not is_nil(e.to_state),
        where: is_nil(e.from_state) or e.from_state != e.to_state,
        order_by: [desc: e.seq],
        limit: 1,
        select: %{at: e.at, state: e.to_state}

    rows =
      from [order, root, revision] in order_roots(Access.orders(scope)),
        # Names the Floor of an existing Work Order, so it reads Floor unfiltered.
        join: floor in Floor,
        on: floor.id == revision.floor_id,
        left_lateral_join: transition in subquery(transition),
        on: root.state in ^(terminal ++ awaiting_customer) and transition.state == root.state,
        left_join: asks in subquery(Ask.addressed_open_by_order(scope)),
        on: asks.order_id == order.id,
        left_join: approvals in subquery(Approvals.waiting_by_order(scope)),
        on: approvals.order_id == order.id,
        select: %{
          id: order.id,
          title: root.title,
          state: root.state,
          spent_nano: root.spent_nano,
          budget_nano: root.budget_nano,
          created_at: type(fragment("uuid_extract_timestamp(?)", order.id), :utc_datetime_usec),
          floor_name: floor.name,
          held_kind: root.held_kind,
          ask_count: coalesce(asks.count, 0),
          approval_count: coalesce(approvals.count, 0),
          ended_at:
            type(
              fragment(
                "CASE WHEN ? IN (?) THEN ? END",
                root.state,
                splice(^terminal),
                transition.at
              ),
              :utc_datetime_usec
            ),
          section:
            fragment(
              "CASE WHEN ? IN (?) THEN 2 WHEN ? OR ? IS NOT NULL OR ? IS NOT NULL THEN 0 ELSE 1 END",
              root.state,
              splice(^terminal),
              ^member? and root.state in ^awaiting_customer and
                coalesce(order.customer_id, order.submitted_by_user_id) ==
                  type(^scope.subject_id, :binary_id),
              asks.count,
              approvals.count
            ),
          attention_at:
            fragment(
              "LEAST(?, ?, CASE WHEN ? THEN ? END)",
              asks.oldest_at,
              approvals.oldest_at,
              ^member? and root.state in ^awaiting_customer and
                coalesce(order.customer_id, order.submitted_by_user_id) ==
                  type(^scope.subject_id, :binary_id),
              transition.at
            )
        }

    from row in subquery(rows),
      order_by: [
        asc: row.section,
        asc_nulls_last: fragment("CASE WHEN ? = 0 THEN ? END", row.section, row.attention_at),
        desc_nulls_last:
          fragment("CASE WHEN ? = 1 THEN ? ELSE ? END", row.section, row.created_at, row.ended_at),
        asc: row.id
      ]
  end

  def get_order(scope, order_id) do
    with {:ok, order} <- Access.order(scope, order_id) do
      detail =
        Order
        |> order_detail(order.id)
        |> select_merge([_order, _root], %{
          approval_waiting:
            exists(
              from request in ApprovalRequest.waiting(),
                join: item in Item,
                on: item.id == request.item_id,
                where: item.order_id == parent_as(:order).id,
                select: 1
            )
        })
        |> Repo.one()

      {:ok, detail}
    end
  end

  @doc false
  def get_order_snapshot(%Scope{kind: :person} = scope, order_id) do
    with {:ok, id} <- Input.parse_id(order_id),
         order when not is_nil(order) <-
           scope
           |> Access.orders()
           |> order_detail(id)
           |> select_merge([_order, root], %{
             root: %{
               station_id: root.station_id,
               profile: root.profile,
               attempt: root.attempt,
               commitment: root.commitment,
               result: root.result,
               returned_attempt: root.returned_attempt
             },
             push_back_count: root.push_back_count
           })
           |> Repo.one() do
      {:ok, order}
    else
      _ -> {:error, :not_found}
    end
  end

  def list_items(scope, order_id, page) do
    with {:ok, order} <- Access.order(scope, order_id) do
      last_state_change =
        from e in Matara.History.Event,
          where: e.item_id == parent_as(:item).id and not is_nil(e.to_state),
          where: is_nil(e.from_state) or e.from_state != e.to_state,
          order_by: [desc: e.seq],
          limit: 1,
          select: e.at

      from(i in Access.items(scope),
        as: :item,
        where: i.order_id == ^order.id,
        select_merge: %{
          created_at: type(fragment("uuid_extract_timestamp(?)", i.id), :utc_datetime_usec),
          state_changed_at: subquery(last_state_change),
          approval_waiting:
            exists(
              from request in ApprovalRequest.waiting(),
                where: request.item_id == parent_as(:item).id,
                select: 1
            )
        }
      )
      |> Page.list(:id, page, fn item ->
        Map.merge(
          Item.project_for_viewer(item, scope),
          Map.take(item, [:created_at, :state_changed_at, :approval_waiting])
        )
      end)
    end
  end

  def list_children(scope, parent_id, page) do
    with {:ok, parent} <- Access.item(scope, parent_id),
         :ok <- children_reader(scope, parent) do
      fields = [:id, :parent_id, :station_id, :title, :state, :budget_nano, :spent_nano]
      parent.id |> Tree.children() |> Page.list(:id, page, &Map.take(&1, fields))
    end
  end

  def budget(scope, item_id) do
    with {:ok, item} <- Access.item(scope, item_id),
         :ok <- Access.supplier(scope, item) do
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

  defp children_reader(%{kind: :runner} = scope, item), do: Access.supplier(scope, item)
  defp children_reader(_scope, _item), do: :ok

  def get_item(scope, item_id) do
    with {:ok, item} <- Access.item(scope, item_id) do
      approval_waiting =
        Repo.exists?(where(ApprovalRequest.waiting(), [request], request.item_id == ^item.id))

      detail =
        Map.merge(Item.project_for_viewer(item, scope), %{
          request: item.request,
          approval_waiting: approval_waiting
        })

      detail =
        if scope.kind == :runner, do: Map.merge(detail, Tree.allocation(item)), else: detail

      {:ok, detail}
    end
  end

  def agent_bootstrap(scope, item_id) do
    with {:ok, view} <- agent_view(scope, item_id) do
      {floor_id, floor_name, revision_id, revision_number, setup} =
        Repo.one!(
          from order in Order,
            join: revision in Revision,
            on: order.revision_id == revision.id,
            # Names the Floor of an existing Work Order, so it reads Floor unfiltered.
            join: floor in Floor,
            on: revision.floor_id == floor.id,
            join: station in Station,
            on: station.revision_id == revision.id and station.id == ^view.station.id,
            where: order.id == ^view.order_id,
            select: {floor.id, floor.name, revision.id, revision.number, station.setup}
        )

      {:ok,
       Map.merge(view, %{
         floor_id: floor_id,
         floor_name: floor_name,
         revision_id: revision_id,
         revision_number: revision_number,
         station: Map.put(view.station, :setup, setup)
       })}
    end
  end

  def agent_view(scope, item_id) do
    with {:ok, item} <- Access.item(scope, item_id),
         :ok <- Access.supplier(scope, item),
         {:ok, config} <- Revisions.agent_configuration(scope, item.station_id, item.profile) do
      %{attachments: attachments} = Attachments.history_detail(config.floor_id, item.attachments)

      fields =
        Map.take(item, [
          :title,
          :request,
          :acceptance,
          :state,
          :attempt,
          :commitment,
          :result,
          :order_id,
          :budget_nano,
          :spent_nano,
          :actual,
          :session
        ])

      {:ok,
       Map.merge(fields, %{
         work_item_id: item.id,
         handoff_rounds: config.handoff_rounds,
         push_back_round: item.push_back_count,
         pending: Inbox.pending(item),
         attachments: attachments,
         station: config.station,
         profile: config.profile,
         stations: with_station_load(config.stations)
       })
       |> Map.merge(agent_customer(item))}
    end
  end

  defp agent_customer(%{parent_id: nil, order_id: order_id}) do
    order = project_order(order_id)

    %{
      kind: "work_order",
      customer_id: order.customer_id,
      submitted_by: order.submitted_by,
      customer_station_name: nil
    }
  end

  defp agent_customer(item) do
    name =
      if item.customer_station_id do
        Repo.one(from s in Station, where: s.id == ^item.customer_station_id, select: s.name)
      end

    %{kind: "work_item", customer_id: nil, submitted_by: nil, customer_station_name: name}
  end

  def extension_for_runner(scope, item_id, identifier) do
    with :ok <- Access.extension_runner(scope),
         true <- Extension.identifier?(identifier),
         %Scope{subject_id: ^item_id, station_id: station_id, run: run} <- scope,
         {:ok, assignment} <- extension_assignment(item_id, station_id),
         {:ok, station_data} <- extension_declaration(assignment, identifier),
         {:ok, context} <- extension_context(assignment, run),
         {:ok, registration} <- Extensions.resolve(identifier) do
      {:ok, Map.merge(registration, %{context: context, station_data: station_data})}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp extension_assignment(item_id, station_id) do
    assignment =
      Repo.one(
        from item in Item,
          where: item.id == ^item_id and item.station_id == ^station_id,
          join: order in Order,
          on: order.id == item.order_id,
          join: revision in Revision,
          on: revision.id == order.revision_id and revision.frozen,
          join: station in Station,
          on: station.id == item.station_id and station.revision_id == revision.id,
          join: floor in Floor,
          on: floor.id == revision.floor_id,
          select: %{
            state: item.state,
            extensions: station.extensions,
            context: %{
              "floor_id" => floor.id,
              "floor_name" => floor.name,
              "revision_id" => revision.id,
              "revision_number" => revision.number,
              "station_id" => station.id,
              "station_name" => station.name,
              "work_order_id" => order.id,
              "work_item_id" => item.id
            }
          }
      )

    case assignment do
      nil -> {:error, :not_found}
      data -> if Item.final?(data), do: {:error, :item_ended}, else: {:ok, data}
    end
  end

  defp extension_declaration(assignment, identifier) do
    case Map.fetch(assignment.extensions, identifier) do
      :error -> {:error, :undeclared_extension}
      {:ok, _} = declared -> declared
    end
  end

  defp extension_context(assignment, run) when is_integer(run),
    do: {:ok, Map.put(assignment.context, "run", run)}

  defp extension_context(_assignment, nil) do
    {:error, {:rule, "The runner token has no assigned launch generation. No request was sent."}}
  end

  def get_input_file(scope, item_id, sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- Access.item(scope, item_id),
         :ok <- Access.supplier(scope, item),
         true <- Enum.any?(item.attachments, &(&1["file_sha256"] == sha256)),
         {:ok, revision} <- item_revision(scope, item) do
      Floors.get_file(scope, revision.floor_id, sha256, Attachments.attached_files(scope))
    else
      false -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp item_revision(scope, item) do
    with {:ok, _station, revision} <- Revisions.runner_station(scope, item.station_id),
         do: {:ok, revision}
  end

  defp with_station_load([]), do: []

  defp with_station_load(stations) do
    ids = Enum.map(stations, & &1.id)

    loads =
      from(item in Item,
        where: item.station_id in ^ids and item.state == "in_work",
        group_by: item.station_id,
        select: {item.station_id, count()}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(stations, fn station ->
      station
      |> Map.take([:name, :title, :job, :profiles])
      |> Map.put(:load, Map.get(loads, station.id, 0))
    end)
  end

  def park_runner(scope, item_id) do
    Transaction.item(scope, item_id, "runner_parked", fn scope, order, item ->
      with :ok <- Access.supplier(scope, item) do
        if not Item.final?(item) and is_nil(Item.parked_since(item)) do
          save_parked(item, %{
            "run" => item.wanted["run"],
            "since" => DateTime.to_iso8601(DateTime.utc_now())
          })
        end

        {:ok, order, nil, [], %{}}
      end
    end)
  end

  @doc "Clears the parked mark for the supplying runner's Work Item."
  def clear_parked(scope, item_id) do
    Transaction.item(scope, item_id, "runner_unparked", fn scope, order, item ->
      with :ok <- Access.supplier(scope, item) do
        item = if item.state == "paused", do: item, else: save_parked(item, nil)
        {:ok, order, item, [], %{}}
      end
    end)
  end

  defdelegate runner_command_allowed(scope), to: Access

  defp save_parked(%{parked: parked} = item, parked), do: item

  defp save_parked(item, parked),
    do: item |> Ecto.Changeset.change(parked: parked) |> Repo.update!()

  def list_repositories(scope, order_id, page) do
    with {:ok, order} <- Access.order(scope, order_id) do
      Repository.list(order.id, page)
    end
  end

  def access_repository(scope, order_id, name, service) do
    with :ok <- repository_service(scope, service),
         {:ok, order} <- Access.order(scope, order_id),
         {:ok, repository} <- Repository.fetch(order.id, name),
         {:ok, %{floor_id: floor_id}} <- Revisions.get_revision(scope, order.revision_id) do
      {:ok, %{repository | floor_id: floor_id}}
    end
  end

  defp repository_service(%{kind: :runner}, _service), do: :ok
  defp repository_service(%{kind: :person}, "upload-pack"), do: :ok
  defp repository_service(_scope, _service), do: {:error, :forbidden}

  def lock_open_item(scope, item_id) do
    with :ok <- Access.runtime(scope),
         {:ok, item} <- Access.item_for(scope, item_id, :runtime),
         {:ok, _order} <- Transaction.lock(item.order_id),
         {:ok, item} <- Access.item_for(scope, item.id, :runtime),
         :ok <- Actions.require_open_state(item, "mint a runner token") do
      {:ok, item}
    end
  end

  def runner_station_id(item_id) do
    item =
      Repo.one(
        from item in Item,
          where: item.id == ^item_id,
          select: map(item, [:state, :wanted, :station_id])
      )

    with %{station_id: station_id} <- item,
         true <- within_runner_lifetime?(item) do
      {:ok, station_id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp within_runner_lifetime?(item) do
    if Item.final?(item) do
      with %{"value" => "stopped", "since" => since} when is_binary(since) <- item.wanted,
           {:ok, stopped_at, _offset} <- DateTime.from_iso8601(since) do
        DateTime.before?(DateTime.utc_now(), DateTime.add(stopped_at, 1, :hour))
      else
        _ -> false
      end
    else
      true
    end
  end

  def create_repository(scope, item_id, attrs) do
    with {:ok, item} <- Access.item(scope, item_id),
         :ok <- Access.supplier(scope, item),
         :ok <- Access.runner_command_allowed(scope, item),
         :ok <- Actions.require_open_state(item, "create_repository", false),
         {:ok, changeset} <- Repository.prepare(item.order_id, attrs),
         {:ok, order} <- Access.order(scope, item.order_id),
         {:ok, %{floor_id: floor_id}} <- Revisions.get_revision(scope, order.revision_id) do
      storage = GitStorage.backend()
      repository = %{Ecto.Changeset.apply_changes(changeset) | floor_id: floor_id}

      case storage.create(repository, fn ->
             record_repository(scope, item_id, changeset)
           end) do
        {:error, why} when is_binary(why) ->
          {:error,
           {:rule,
            "Could not create Repository #{Ecto.Changeset.get_field(changeset, :name)}: #{why}"}}

        result ->
          result
      end
    end
  end

  defp record_repository(scope, item_id, changeset) do
    Transaction.item(scope, item_id, "repository_created", fn scope, order, item ->
      with :ok <- Access.supplier(scope, item),
           :ok <- Access.runner_command_allowed(scope, item),
           :ok <- Actions.require_open_state(item, "create_repository", false),
           {:ok, repository} <- Repo.insert(changeset) do
        detail = %{
          repository_id: repository.id,
          name: repository.name,
          deliverable: repository.deliverable
        }

        {:ok, order, Repository.project(repository), [item], detail}
      end
    end)
  end

  defdelegate attached_files(scope), to: Attachments
  defdelegate file_attachable?(scope, floor_id, sha256), to: Attachments
  defdelegate list_approval_requests(scope, page), to: Approvals
  defdelegate get_approval_request(scope, id), to: Approvals
  defdelegate answer_approval_request(scope, id, attrs), to: Approvals
  defdelegate needs_you_order_count(scope), to: Approvals
  defdelegate revoke_runner_token(scope, item_id, token_id), to: Approvals

  def floor_has_orders?(floor_id) do
    Repo.exists?(
      from order in Order,
        join: revision in Revision,
        on: order.revision_id == revision.id,
        where: revision.floor_id == ^floor_id
    )
  end

  def list_asks(scope, order_id, page) do
    with {:ok, order} <- Access.order(scope, order_id),
         {:ok, query} <- Ask.filter(scope, order.id, page) do
      Page.list(query, :id, page, &Ask.project/1)
    end
  end

  def submit_order(scope, attrs) do
    with :ok <- Access.person_writer(scope),
         {:ok, values} <-
           Input.parse(
             attrs,
             [floor_id: :id, revision_id: :id, customer_email: {:nonempty_string, 160}] ++
               @owner_fields,
             [:revision_id, :customer_email | @owner_keys]
           ),
         {:ok, values} <- resolve_customer(scope, values) do
      Transaction.run(scope, "submitted", fn ->
        with {:ok, %{floor_id: floor_id, revision_id: revision_id, station_id: station_id}} <-
               Revisions.freeze_for_order(scope, values.floor_id, Map.get(values, :revision_id)),
             :ok <- Revisions.check_extension_references(revision_id),
             :ok <- Revisions.check_secret_references(floor_id, revision_id),
             {:ok, item_values} <- item_attrs(scope, attrs, revision_id, floor_id, station_id),
             {:ok, order} <-
               %Order{
                 revision_id: revision_id,
                 submitted_by_user_id: scope.subject_id
               }
               |> Order.owner_changeset(values)
               |> Repo.insert(),
             {:ok, root} <- insert_item(order, nil, item_values),
             {:ok, order} <-
               order |> Ecto.Changeset.change(root_item_id: root.id) |> Repo.update() do
          data = %{
            budget_nano: root.budget_nano,
            profile: root.profile,
            customer_id: order.customer_id,
            due_on: owner_event_value(order.due_on),
            to_state: root.state,
            target_station_id: root.station_id
          }

          data = Map.merge(data, Attachments.history_detail(floor_id, root.attachments))

          {:ok, order, project_order(order.id), [root], data}
        end
      end)
    end
  end

  defp resolve_customer(_scope, %{customer_email: email, customer_id: id})
       when not is_nil(email) and not is_nil(id),
       do: Input.invalid(:customer_email, "give either customer_email or customer_id")

  defp resolve_customer(scope, %{customer_email: email} = values) when is_binary(email) do
    case Matara.Accounts.get_person_by_email(scope, email) do
      {:ok, person} -> {:ok, Map.put(values, :customer_id, person.id)}
      {:error, :not_found} -> Input.invalid(:customer_email, "must identify a visible person")
    end
  end

  defp resolve_customer(_scope, values), do: {:ok, values}

  def create_child(scope, parent_id, attrs) do
    Transaction.item(scope, parent_id, "created", fn scope, order, parent ->
      with :ok <- Access.supplier(scope, parent),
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

  defdelegate list_runs(scope, floor_id, page), to: Run, as: :list
  defdelegate report_actual(scope, item_id, attrs), to: Run
  defdelegate report_session(scope, item_id, attrs), to: Run

  def report_spend(scope, item_id, attrs) do
    Transaction.item(scope, item_id, "spend_reported", fn scope, order, item ->
      with :ok <- Access.supplier(scope, item),
           {:ok, %{amount_nano: amount}} <- Input.parse(attrs, amount_nano: :integer) do
        item = save_parked(item, nil)

        if amount == 0 do
          {:ok, order, SpendReport.receipt(item, nil), [], %{}}
        else
          Tree.report_spend(order, item, SpendReport.new(item, amount, attrs))
        end
      end
    end)
  end

  def ask(scope, item_id, attrs) do
    Transaction.item(scope, item_id, "ask_asked", :own_or_child, fn scope, order, item ->
      with :ok <- Access.runner_command_allowed(scope, item),
           {:ok, ask} <- Ask.ask(scope, order, item, attrs) do
        data = %{
          ask_id: ask.id,
          text: ask.text,
          wait: ask.wait,
          refresh_wanted: ask.wait,
          wanted_item_id: ask.asking_item_id,
          target_item_id: ask.asked_to_item_id,
          asked_to: Ask.recipient(ask),
          regarding_id: ask.regarding_id
        }

        data =
          if ask.asked_to_kind == "station",
            do: Map.put(data, :target_station_id, ask.asked_to_id),
            else: data

        value = Map.put(Ask.project(ask), :asked_to, Ask.named_recipient(ask))
        {:ok, order, value, [item], data}
      end
    end)
  end

  def answer_ask(scope, ask_id, attrs) do
    Transaction.run(scope, "ask_answered", fn ->
      with {:ok, {_ask, item}} <- Access.ask(scope, ask_id),
           {:ok, order} <- Transaction.lock(item.order_id),
           {:ok, {ask, item}} <- Access.ask(scope, ask_id),
           :ok <- Access.runner_command_allowed(scope, item),
           {:ok, ask} <- Ask.answer(ask, scope, attrs) do
        data = %{
          answer: ask.answer,
          refresh_wanted: ask.wait,
          wanted_item_id: ask.asking_item_id,
          ask_id: ask.id,
          target_item_id: ask.asking_item_id,
          target_station_id: ask.asking_station_id
        }

        {:ok, order, Ask.project(ask), [item], data}
      end
    end)
  end

  defp child_target(%{"supplier" => _name, "supplying_station_id" => _id}),
    do: Input.invalid(:supplier, "give either supplier or supplying_station_id")

  defp child_target(%{"supplier" => _name} = attrs) do
    with {:ok, %{supplier: name}} <- Input.parse(attrs, supplier: {:nonempty_string, 64}),
         do: {:ok, {:name, name}}
  end

  defp child_target(attrs) do
    with {:ok, %{supplying_station_id: id}} <- Input.parse(attrs, supplying_station_id: :id),
         do: {:ok, {:id, id}}
  end

  defp item_attrs(scope, attrs, revision_id, floor_id, station_id) do
    with {:ok, values} <- Input.parse(attrs, @item_fields, @optional_item_fields),
         {:ok, profile} <- Revisions.select_profile(revision_id, station_id, values[:profile]),
         {:ok, attachments} <-
           Attachments.validate(scope, floor_id, Map.get(attrs, "attachments", [])) do
      {:ok,
       Map.merge(values, %{station_id: station_id, profile: profile, attachments: attachments})}
    end
  end

  defp insert_item(order, parent, values) do
    item = %Item{
      order_id: order.id,
      wanted: Wanted.initial(),
      parent_id: parent && parent.id,
      customer_station_id: parent && parent.station_id
    }

    Repo.insert(struct!(item, values))
  end

  defp order_roots(query) do
    from o in query,
      as: :order,
      join: i in Item,
      as: :root,
      on: i.id == o.root_item_id,
      join: r in Revision,
      on: r.id == o.revision_id
  end

  defp order_detail(query, id) do
    query
    |> where([order], order.id == ^id)
    |> with_root()
    |> select_merge([_order, root], %{request: root.request, acceptance: root.acceptance})
  end

  defp with_root(query) do
    from [o, i, r] in order_roots(query),
      select: %{
        id: o.id,
        revision_id: o.revision_id,
        floor_id: r.floor_id,
        root_item_id: i.id,
        title: i.title,
        created_at: type(fragment("uuid_extract_timestamp(?)", o.id), :utc_datetime_usec),
        submitted_by: %{kind: "person", id: o.submitted_by_user_id},
        customer_id: o.customer_id,
        due_on: o.due_on,
        state: i.state,
        held_kind: i.held_kind,
        budget_nano: i.budget_nano,
        spent_nano: i.spent_nano
      }
  end

  defp project_order(id), do: Repo.one(with_root(from o in Order, where: o.id == ^id))

  defp owner_event_value(%Date{} = date), do: Date.to_iso8601(date)
  defp owner_event_value(value), do: value
end
