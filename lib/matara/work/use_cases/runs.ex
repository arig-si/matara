defmodule Matara.Work.UseCases.Runs do
  import Ecto.Query
  import Matara.Input, only: [parse_input: 2, parse_input: 3, invalid_input: 2]
  import Matara.Revisions, only: [revisions: 0, stations: 0]
  import Matara.Work.Item, only: [is_supplier: 2]
  import Matara.Work.Transaction, only: [run_on_item: 4, run_on_item: 5]

  alias Matara.{Extensions, Floors, Input, Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Extensions.Extension
  alias Matara.Work.{ApprovalSession, Attachments, Item, Order, Queries, Transaction}

  @actual_values ~w(running waiting suspended stopped crashed image_incompatible)
  @report_rules [
    waiting_for: {:nonempty_string, 200},
    until: :string,
    reason: {:string, 2_000},
    retry: {:at_least, 1},
    retries: {:at_least, 1},
    turn: {:at_least, 1},
    crashes: {:at_least, 0},
    run: {:at_least, 0}
  ]
  @actual_rules Keyword.take(@report_rules, [:waiting_for, :reason, :crashes, :run])
  @session_rules Keyword.delete(@report_rules, :crashes)
  @session_fields Keyword.keys(@session_rules)
  @session_statuses %{
    "working" => {[], [:turn, :run]},
    "idle" => {[], [:reason, :run]},
    "waiting" => {[:waiting_for], [:until, :reason, :turn, :run]},
    "retrying" => {[:until, :retry, :retries], [:reason, :turn, :run]},
    "gave_up" => {[:reason], [:turn, :run]}
  }

  def agent_bootstrap(scope, item_id) do
    with {:ok, view} <- agent_view(scope, item_id) do
      {floor_id, floor_name, revision_id, revision_number, setup} =
        Repo.one!(
          from order in Order,
            join: revision in ^revisions(),
            on: order.revision_id == revision.id,
            join: floor in ^Floors.floors_including_deleted(),
            on: revision.floor_id == floor.id,
            join: station in ^stations(),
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
    with {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
         :ok <- authorize(scope, :agent_view, item),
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
         pending: Queries.Inboxes.pending(item),
         attachments: attachments,
         station: config.station,
         profile: config.profile,
         stations: with_station_load(config.stations)
       })
       |> Map.merge(agent_customer(item))}
    end
  end

  defp agent_customer(%{parent_id: nil, order_id: order_id}) do
    order = Queries.Orders.project_order(order_id)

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
        Repo.one(from s in stations(), where: s.id == ^item.customer_station_id, select: s.name)
      end

    %{kind: "work_item", customer_id: nil, submitted_by: nil, customer_station_name: name}
  end

  def extension_for_runner(scope, item_id, identifier) do
    with :ok <- authorize(scope, :extension_for_runner),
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
          join: revision in ^revisions(),
          on: revision.id == order.revision_id and revision.frozen,
          join: station in ^stations(),
          on: station.id == item.station_id and station.revision_id == revision.id,
          join: floor in ^Floors.floors_including_deleted(),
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
    run_on_item(scope, item_id, "runner_parked", fn scope, order, item ->
      with :ok <- authorize(scope, :park_runner, item) do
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

  def clear_parked(scope, item_id) do
    run_on_item(scope, item_id, "runner_unparked", fn scope, order, item ->
      with :ok <- authorize(scope, :clear_parked, item) do
        item = if item.state == "paused", do: item, else: save_parked(item, nil)
        {:ok, order, item, [], %{}}
      end
    end)
  end

  def save_parked(%{parked: parked} = item, parked), do: item

  def save_parked(item, parked),
    do: item |> Ecto.Changeset.change(parked: parked) |> Repo.update!()

  def list_runs(scope, floor_id, page) do
    with :ok <- authorize(scope, :list_runs),
         {:ok, floor_id} <- Input.parse_uuid(floor_id),
         {:ok, _floor} <- Floors.fetch_floor(floor_id) do
      query =
        from item in Item,
          join: order in Order,
          on: item.order_id == order.id,
          join: revision in ^revisions(),
          on: order.revision_id == revision.id,
          join: station in ^stations(),
          on: item.station_id == station.id,
          where: revision.floor_id == ^floor_id,
          where:
            fragment(
              "(?->>'value', ?->>'value') IS DISTINCT FROM ('stopped', 'stopped')",
              item.wanted,
              item.actual
            ),
          select: %{
            id: item.id,
            supplying_station_id: station.id,
            station_name: station.name,
            profiles: station.profiles,
            profile_name: item.profile,
            wanted: item.wanted,
            actual: item.actual,
            image:
              fragment(
                "CASE WHEN json_typeof(? #> '{docker,image}') = 'string' THEN ? #>> '{docker,image}' END",
                revision.runtime,
                revision.runtime
              )
          }

      query
      |> Page.paginate(:id, page, &Function.identity/1)
      |> Page.map_page(&launch_details/1)
    else
      :error -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp launch_details(row) do
    with {:ok, profile} <- Revisions.selected_profile(row.profiles, row.profile_name) do
      details = Map.drop(row, [:id, :profiles, :profile_name])
      {:ok, Map.merge(details, %{work_item_id: row.id, profile: profile})}
    end
  end

  def report_actual(scope, id, attrs) do
    run_on_item(scope, id, "actual_changed", :runtime, fn scope, order, item ->
      with :ok <- authorize(scope, :report_actual),
           {:ok, %{value: value}} <- parse_input(attrs, value: @actual_values),
           {:ok, values} <- actual_fields(value, attrs),
           :ok <- check_generation(item, values[:run]),
           :ok <- check_actual_intent(item, value, values) do
        old = item.actual || %{}

        fields = %{
          waiting_for: values[:waiting_for],
          reason: values[:reason],
          crashes: Map.get(values, :crashes, Map.get(old, "crashes", 0)),
          run: Map.get(values, :run, Map.get(old, "run", 0))
        }

        store_report(order, item, :actual, "value", value, fields)
      end
    end)
  end

  def report_session(scope, id, attrs) do
    run_on_item(scope, id, "session_changed", fn scope, order, item ->
      with :ok <- authorize(scope, :report_session, item),
           {:ok, %{status: status}} <- parse_input(attrs, status: Map.keys(@session_statuses)),
           {:ok, output} <- setup_output(status, attrs),
           {:ok, values} <- session_fields(status, attrs),
           :ok <- check_generation(item, values.run),
           :ok <- verify_approval_wait(scope, order, item, values) do
        fields = Map.new(@session_fields, &{&1, values[&1]})
        store_report(order, item, :session, "status", status, fields, output)
      end
    end)
  end

  defp actual_fields("image_incompatible", attrs) do
    rules = [run: {:at_least, 1}, reason: {:nonblank_string, 2_000}]

    with {:ok, values} <- parse_fields(attrs, rules, [:run, :reason], [:waiting_for, :crashes]) do
      {:ok, Map.update!(values, :reason, &String.trim/1)}
    end
  end

  defp actual_fields("waiting", attrs),
    do: parse_fields(attrs, @actual_rules, [:waiting_for], [])

  defp actual_fields(_value, attrs),
    do: parse_fields(attrs, @actual_rules, [], [:waiting_for])

  defp session_fields("waiting", %{"waiting_for" => "approval"} = attrs) do
    rules = [
      waiting_for: ["approval"],
      run: :integer,
      turn: {:at_least, 1},
      runner_session_id: :id
    ]

    parse_fields(attrs, rules, Keyword.keys(rules), [:until, :reason, :retry, :retries])
  end

  defp session_fields(status, attrs) do
    {required, optional} = Map.fetch!(@session_statuses, status)
    refused = @session_fields -- (required ++ optional)

    rules =
      if status == "gave_up",
        do: Keyword.put(@session_rules, :reason, {:nonempty_string, 2_000}),
        else: @session_rules

    with {:ok, values} <- parse_fields(attrs, rules, [:run | required], refused),
         :ok <- check_until(values),
         :ok <- check_retries(values) do
      {:ok, values}
    end
  end

  defp setup_output(_status, attrs) when not is_map_key(attrs, "setup_output"), do: {:ok, nil}

  defp setup_output("gave_up", %{"setup_output" => output}) when is_binary(output) do
    if Regex.match?(~r/\A.{0,2000}\z/su, output),
      do: {:ok, output},
      else: invalid_input(:setup_output, "must contain at most 2000 Unicode characters")
  end

  defp setup_output("gave_up", _attrs), do: invalid_input(:setup_output, "must be a string")

  defp setup_output(_status, _attrs),
    do: invalid_input(:setup_output, "is not allowed for this report")

  defp verify_approval_wait(scope, order, item, %{runner_session_id: _} = values),
    do: ApprovalSession.verify(scope, order, item, values)

  defp verify_approval_wait(_scope, _order, _item, _values), do: :ok

  defp parse_fields(attrs, rules, required, refused) do
    case Enum.find(refused, &Map.has_key?(attrs, Atom.to_string(&1))) do
      nil ->
        rules = Keyword.drop(rules, refused)

        optional =
          for {field, _rule} <- rules,
              field not in required,
              field == :reason or not Map.has_key?(attrs, Atom.to_string(field)),
              do: field

        parse_input(attrs, rules, optional)

      field ->
        invalid_input(field, "is not allowed for this report")
    end
  end

  defp check_until(%{until: until}) do
    rfc3339 =
      ~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?([Zz]|[+-][0-9]{2}:[0-9]{2})\z/

    with true <- Regex.match?(rfc3339, until),
         {:ok, _timestamp, _offset} <- DateTime.from_iso8601(String.upcase(until)) do
      :ok
    else
      _ -> invalid_input(:until, "must be an RFC 3339 time")
    end
  end

  defp check_until(_values), do: :ok

  defp check_retries(%{retry: retry, retries: retries}) when retries < retry,
    do: invalid_input(:retries, "must be at least retry")

  defp check_retries(_values), do: :ok

  defp check_generation(%{actual: %{"run" => previous}}, run)
       when is_integer(run) and run < previous,
       do: {:error, :conflict}

  defp check_generation(_item, _run), do: :ok

  defp check_actual_intent(item, "image_incompatible", %{run: run, reason: reason}) do
    cond do
      run < item.wanted["run"] ->
        {:error, :conflict}

      match?(%{"value" => "image_incompatible", "run" => ^run, "reason" => ^reason}, item.actual) ->
        :ok

      item.wanted["value"] == "running" ->
        :ok

      true ->
        {:error, :conflict}
    end
  end

  defp check_actual_intent(%{held_kind: "image_incompatible", wanted: wanted}, value, _fields) do
    if wanted["value"] == "stopped" and value == "stopped",
      do: :ok,
      else: {:error, :conflict}
  end

  defp check_actual_intent(_item, _value, _fields), do: :ok

  defp store_report(order, item, field, state_key, state, fields, output \\ nil) do
    previous = Map.get(item, field) || %{}

    facts =
      Map.new(fields, fn {key, value} -> {Atom.to_string(key), value} end)
      |> Map.put(state_key, state)

    same_report? = Map.delete(previous, "since") == facts

    updated =
      case {field, same_report?, item.held_kind} do
        {:session, true, kind} when kind != "gave_up" ->
          item

        {:session, _, _} ->
          Item.put_setup_output(item, output)

        {:actual, false, _} when state == "image_incompatible" ->
          %{item | held_kind: state, held_detail: fields.reason}

        {:actual, _, _} ->
          item
      end

    if same_report? and updated == item do
      {:ok, order, Item.project(item), [], %{}}
    else
      data =
        Map.merge(fields, %{
          old: previous[state_key],
          new: state,
          target_station_id: item.station_id,
          refresh_wanted: true
        })

      report =
        if same_report?,
          do: previous,
          else: Map.put(facts, "since", report_since(field, previous, facts))

      updated = Map.put(updated, field, report)

      updated =
        if field == :session and updated.held_kind == "gave_up" and is_binary(output),
          do: %{updated | held_detail: report["reason"]},
          else: updated

      Transaction.update_item(order, item, updated, data)
    end
  end

  defp report_since(
         :actual,
         %{"value" => "running", "run" => run, "since" => since},
         %{"value" => "running", "run" => run}
       ),
       do: since

  defp report_since(_field, _previous, _facts), do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp authorize(%Scope{kind: :runner}, :extension_for_runner), do: :ok
  defp authorize(%Scope{kind: :system}, :extension_for_runner), do: :ok
  defp authorize(%Scope{kind: :runtime}, :list_runs), do: :ok
  defp authorize(%Scope{kind: :runtime}, :report_actual), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :agent_view, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :park_runner, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :clear_parked, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :report_session, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
