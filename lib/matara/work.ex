defmodule Matara.Work do
  @moduledoc "Work Orders, their item trees, and the commands that change them."

  import Ecto.Query
  alias Matara.{Extensions, Floors, Inbox, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Extensions.Extension
  alias Matara.Floors.Floor
  alias Matara.Revisions.{Revision, Station}

  alias Matara.Input
  import Matara.Input, only: [parse_input: 2, parse_input: 3, invalid_input: 2]
  import Matara.Page, only: [paginate: 4, paginate: 6]

  alias Matara.Work.{
    Access,
    Actions,
    Approvals,
    Ask,
    Attachments,
    GitStorage,
    Heartbeat,
    Item,
    Order,
    Repository,
    Run,
    RunnerTokens,
    SpendReport,
    Transaction,
    Transcripts,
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

  defdelegate list_runs(scope, floor_id, page), to: Run, as: :list
  defdelegate report_actual(scope, id, attrs), to: Run
  defdelegate report_session(scope, id, attrs), to: Run
  defdelegate report_heartbeat(scope, floor_id, attrs), to: Heartbeat, as: :report
  defdelegate report_runner_heartbeat(scope, item_id, attrs), to: Heartbeat, as: :report_runner
  defdelegate subscribe_order_heartbeats(order_id), to: Heartbeat, as: :subscribe_order
  defdelegate append_transcript(scope, item_id, attrs), to: Transcripts, as: :append
  defdelegate read_transcript(scope, item_id, requested_attempt), to: Transcripts, as: :read
  defdelegate mint_runner_token(scope, item_id, attrs), to: RunnerTokens, as: :mint
  defdelegate authenticate_runner_token(token), to: RunnerTokens, as: :authenticate
  defdelegate refresh_runner_scope(scope), to: RunnerTokens, as: :refresh_scope
  defdelegate revoke_runner_token(scope, token), to: RunnerTokens, as: :revoke
  defdelegate list_approval_requests(scope, page), to: Approvals
  defdelegate get_approval_request(scope, id), to: Approvals
  defdelegate answer_approval_request(scope, id, attrs), to: Approvals
  defdelegate list_approval_signals(scope, order_id, page), to: Approvals
  defdelegate needs_you_order_count(scope), to: Approvals
  defdelegate get_approval_session(scope, item_id, params), to: Approvals, as: :get_session
  defdelegate claim_approval_session(scope, item_id, attrs), to: Approvals, as: :claim_session

  defdelegate release_approval_session(scope, item_id, params),
    to: Approvals,
    as: :release_session

  defdelegate raise_approval_request(scope, item_id, attrs), to: Approvals, as: :raise_request

  defdelegate get_runner_approval_request(scope, item_id, id, params),
    to: Approvals,
    as: :get_request

  defdelegate close_approval_request(scope, item_id, id, attrs), to: Approvals, as: :close_request

  defdelegate record_approval_diagnostic(scope, item_id, request_id, attrs),
    to: Approvals,
    as: :record_diagnostic

  defdelegate approval_wake_revision(scope, item_id), to: Approvals, as: :wake_revision
  defdelegate order_approval_waiting?(order_id), to: Approvals, as: :order_waiting?
  defdelegate approval_waiting_item_ids(item_ids), to: Approvals, as: :waiting_item_ids
  defdelegate approvals_waiting_by_order(scope), to: Approvals, as: :waiting_by_order
  defdelegate visible_orders(scope), to: Access, as: :orders
  defdelegate visible_items(scope), to: Access, as: :items
  defdelegate fetch_visible_item(scope, id), to: Access, as: :item
  defdelegate fetch_visible_ask(scope, id), to: Access, as: :ask
  defdelegate filter_asks(scope, order_id, params), to: Ask, as: :filter
  defdelegate ask_recipient(ask), to: Ask, as: :recipient
  defdelegate ask_addressed_to?(ask, scope), to: Ask, as: :addressed_to?
  defdelegate addressed_open_asks_by_order(scope), to: Ask, as: :addressed_open_by_order
  defdelegate item_final?(item), to: Item, as: :final?
  defdelegate final_item_states(), to: Item, as: :final_states
  defdelegate subscribe_item_ended(id), to: Item, as: :subscribe_ended
  defdelegate unsubscribe_item_ended(id), to: Item, as: :unsubscribe_ended
  defdelegate validate_attachment_input(entries), to: Attachments, as: :validate_input
  defdelegate git_storage_backend(), to: GitStorage, as: :backend

  def order_roots(query) do
    from o in query,
      as: :order,
      join: i in Item,
      as: :root,
      on: i.id == o.root_item_id,
      join: r in Revision,
      on: r.id == o.revision_id
  end

  def list_orders(scope, page) do
    with {:ok, filters} <-
           parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]) do
      query = with_root(Access.orders(scope))

      query =
        if floor = filters[:floor_id],
          do: where(query, [_, _, r], r.floor_id == ^floor),
          else: query

      direction = if filters[:order] == "desc", do: :desc, else: :asc
      paginate(query, :id, page, &Function.identity/1, :id, direction)
    end
  end

  def get_order(scope, order_id) do
    with {:ok, order} <- Access.order(scope, order_id) do
      {:ok, Order |> order_detail(order.id) |> Repo.one()}
    end
  end

  @doc false
  def get_order_snapshot(%Scope{kind: :person} = scope, order_id) do
    with {:ok, id} <- Input.parse_uuid(order_id),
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
          state_changed_at: subquery(last_state_change)
        }
      )
      |> paginate(:id, page, fn item ->
        Map.merge(
          Item.project_for_viewer(item, scope),
          Map.take(item, [:created_at, :state_changed_at])
        )
      end)
    end
  end

  def list_children(scope, parent_id, page) do
    with {:ok, parent} <- Access.item(scope, parent_id),
         :ok <- children_reader(scope, parent) do
      fields = [:id, :parent_id, :station_id, :title, :state, :budget_nano, :spent_nano]
      parent.id |> Tree.children() |> paginate(:id, page, &Map.take(&1, fields))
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
      detail = Map.put(Item.project_for_viewer(item, scope), :request, item.request)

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
      paginate(query, :id, page, &Ask.project/1)
    end
  end

  def submit_order(scope, attrs) do
    with :ok <- Access.person_writer(scope),
         {:ok, values} <-
           parse_input(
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
       do: invalid_input(:customer_email, "give either customer_email or customer_id")

  defp resolve_customer(scope, %{customer_email: email} = values) when is_binary(email) do
    case Matara.Accounts.get_person_by_email(scope, email) do
      {:ok, person} -> {:ok, Map.put(values, :customer_id, person.id)}
      {:error, :not_found} -> invalid_input(:customer_email, "must identify a visible person")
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

  def report_spend(scope, item_id, attrs) do
    Transaction.item(scope, item_id, "spend_reported", fn scope, order, item ->
      with :ok <- Access.supplier(scope, item),
           {:ok, %{amount_nano: amount}} <- parse_input(attrs, amount_nano: :integer) do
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
    do: invalid_input(:supplier, "give either supplier or supplying_station_id")

  defp child_target(%{"supplier" => _name} = attrs) do
    with {:ok, %{supplier: name}} <- parse_input(attrs, supplier: {:nonempty_string, 64}),
         do: {:ok, {:name, name}}
  end

  defp child_target(attrs) do
    with {:ok, %{supplying_station_id: id}} <- parse_input(attrs, supplying_station_id: :id),
         do: {:ok, {:id, id}}
  end

  defp item_attrs(scope, attrs, revision_id, floor_id, station_id) do
    with {:ok, values} <- parse_input(attrs, @item_fields, @optional_item_fields),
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
