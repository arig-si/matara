defmodule Matara.Work do
  @moduledoc false

  import Ecto.Query

  alias Matara.{Floors, Input, Page, Repo, Revisions}

  alias Matara.Work.{
    ApprovalRequest,
    Approvals,
    Attachments,
    InboxProjection,
    RepositoryAccess,
    RunnerReport,
    Runners,
    RunnerView,
    RunnerStream,
    RunnerTokens,
    Text,
    Transcripts
  }

  alias Matara.Work.{Ids, Policy, Queries, Runner, UseCases, Views}
  alias Matara.Work.WorkOrder.Params

  defdelegate get_work_order(scope, id), to: UseCases.WorkOrders
  defdelegate list_work_orders(scope, page), to: UseCases.WorkOrders
  defdelegate list_screen_work_orders(scope, limit), to: UseCases.WorkOrders
  defdelegate needs_you_work_order_count(scope), to: UseCases.WorkOrders
  defdelegate floor_work_order_stats(scope, floor_ids), to: UseCases.WorkOrders
  defdelegate floor_has_work_orders?(floor_id), to: Queries.WorkOrders
  defdelegate subscribe_work_orders, to: Queries.WorkOrders
  defdelegate root_push_back(work_order_id), to: Queries.WorkOrders
  defdelegate list_history(scope, work_order_id, page), to: UseCases.WorkOrders
  defdelegate history_kinds, to: Queries.WorkOrders
  defdelegate subscribe_history(scope, work_order_id), to: UseCases.WorkOrders
  defdelegate unsubscribe_history(work_order_id), to: Queries.WorkOrders

  defdelegate get_work_item(scope, id), to: UseCases.WorkItems
  defdelegate list_work_items(scope, work_order_id, page), to: UseCases.WorkItems
  defdelegate list_children(scope, parent_id, page), to: UseCases.WorkItems
  defdelegate get_budget(scope, work_item_id), to: UseCases.WorkItems
  defdelegate list_troubled_work_items(scope, work_order_id, page), to: UseCases.WorkItems

  defdelegate list_asks(scope, work_order_id, page), to: UseCases.Asks
  defdelegate list_addressed_open_asks(scope, work_order_id, page), to: UseCases.Asks
  defdelegate ask_recipient_name(ask), to: Queries.Asks
  defdelegate ask_addressed_to?(ask, scope), to: Queries.Asks

  def list_waiting_approval_requests(scope, work_order_id, page) do
    with {:ok, id} <- Queries.WorkOrders.visible_work_order_id(scope, work_order_id) do
      from(request in waiting_requests(answerable_requests(scope)),
        join: item in Views.WorkItem,
        on: item.id == request.work_item_id,
        join: station in ^Revisions.stations(),
        on: station.id == item.station_id,
        where: request.work_order_id == ^id,
        select: %{
          id: request.id,
          work_item_id: request.work_item_id,
          station_id: station.id,
          station_name: station.name,
          tool_name: request.tool_name,
          title: request.title,
          state: request.state,
          raised_at: request.raised_at
        }
      )
      |> Page.paginate(:id, page, & &1)
    end
  end

  def work_order_approval_waiting?(work_order_id),
    do: Repo.exists?(where(waiting_requests(), [r], r.work_order_id == ^work_order_id))

  def approval_waiting_work_item_ids(work_item_ids) do
    from(request in waiting_requests(),
      where: request.work_item_id in ^work_item_ids,
      distinct: true,
      select: request.work_item_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp waiting_requests(query \\ ApprovalRequest),
    do: where(query, [request], request.state == "waiting")

  defdelegate submit_work_order(scope, attrs, opts \\ []), to: UseCases.WorkOrders

  defdelegate commit_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate push_back_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate amend_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate return_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate accept_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate reject_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate cancel_work_item(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate create_child(scope, parent_id, attrs), to: UseCases.WorkItems
  defdelegate create_child_work_item(scope, parent_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate change_profile(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate report_spend(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate change_budget(scope, work_item_id, attrs, opts \\ []), to: UseCases.WorkItems
  defdelegate act(scope, work_item_id, action, attrs), to: UseCases.WorkItems
  defdelegate list_unread_entries(scope, work_item_id), to: UseCases.WorkItems
  defdelegate mark_entries_read(scope, work_item_id, position), to: UseCases.WorkItems
  defdelegate read_inbox(scope, work_item_id), to: UseCases.WorkItems
  defdelegate subscribe_inbox(scope, work_item_id), to: UseCases.WorkItems
  defdelegate unsubscribe_inbox(work_item_id), to: UseCases.WorkItems

  defdelegate post_ask(scope, work_item_id, attrs), to: UseCases.Asks
  defdelegate post_answer(scope, ask_id, attrs), to: UseCases.Asks
  defdelegate answer_ask(scope, ask_id, attrs, opts \\ []), to: UseCases.Asks

  defdelegate attached_files(scope), to: Attachments

  defdelegate validate_attachment_input(entries),
    to: Matara.Work.AttachmentInput,
    as: :validate_input

  def get_input_file(scope, work_item_id, sha256) when is_binary(sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- find_runner_item(work_item_id),
         :ok <- Policy.authorize(scope, :read_input, item),
         true <- Attachments.input_attached?(item.id, sha256) || {:error, :not_found} do
      Floors.get_file(scope, floor_id(item.work_order_id), sha256, attached_files(scope))
    end
  end

  def get_input_file(_scope, _work_item_id, _sha256), do: {:error, :not_found}

  defp floor_id(work_order_id),
    do: Repo.one!(from o in Views.WorkOrder, where: o.id == ^work_order_id, select: o.floor_id)

  def get_runner_view(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_runner_view, work_item_id),
         do: RunnerView.get(scope, item)
  end

  def get_runner_bootstrap(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_runner_view, work_item_id),
         do: RunnerView.bootstrap(scope, item)
  end

  defdelegate extension_for_runner(scope, work_item_id, identifier),
    to: RunnerView,
    as: :extension

  defdelegate authorize_repository_creation(scope, work_item_id),
    to: RepositoryAccess,
    as: :authorize_creation

  defdelegate authorize_repository_access(scope, action, work_order_id),
    to: RepositoryAccess,
    as: :authorize

  defdelegate record_repository_created(work_order, repository),
    to: RepositoryAccess,
    as: :record_created

  defdelegate notify_repository_created(work_order), to: RepositoryAccess, as: :notify

  defdelegate parse_work_item_id(id), to: Ids
  defdelegate parse_ask_id(id), to: Ids
  defdelegate work_item_wanted(row), to: Views.WorkItemWanted, as: :wanted
  defdelegate setup_output(runner), to: Views.WorkItemRunner

  defdelegate refresh_runner_scope(scope), to: RunnerTokens, as: :refresh
  defdelegate runner_command_allowed(scope), to: RunnerView, as: :command_allowed
  defdelegate work_item_ended?(item), to: RunnerView, as: :ended?

  def subscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, InboxProjection.ended_topic(work_item_id))

  def unsubscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, InboxProjection.ended_topic(work_item_id))

  def get_runner_wake(scope, work_item_id) do
    with {:ok, item} <- authorize_own_work_item(scope, :read_inbox, work_item_id),
         do: {:ok, RunnerView.wake(item)}
  end

  defp authorize_own_work_item(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.fetch(scope, work_item_id),
         :ok <- Policy.authorize(scope, action, item),
         do: {:ok, item}
  end

  def report_heartbeat(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_heartbeat, work_item_id),
         {:ok, run} <- RunnerReport.heartbeat(attrs),
         do: Runners.report_heartbeat(item, run)
  end

  def report_heartbeats(scope, floor_id, attrs) do
    with :ok <- Policy.authorize(scope, :report_heartbeats),
         {:ok, floor_id} <- existing_floor(floor_id),
         {:ok, beats} <- RunnerReport.heartbeats(attrs) do
      Runners.report_heartbeats(floor_id, beats)
      {:ok, %{}}
    end
  end

  def list_runs(scope, floor_id, page) do
    with :ok <- Policy.authorize(scope, :list_runs),
         {:ok, floor_id} <- existing_floor(floor_id),
         {:ok, page} <-
           floor_id
           |> runs()
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format())
           |> Page.map_page(&run/1) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  defp runs(floor_id) do
    from wanted in Views.WorkItemWanted,
      join: item in Views.WorkItem,
      on: item.id == wanted.id,
      join: work_order in Views.WorkOrder,
      on: work_order.id == wanted.work_order_id,
      join: revision in ^Revisions.revisions(),
      on: revision.id == work_order.revision_id,
      join: station in ^Revisions.stations(),
      on: station.id == item.station_id,
      left_join: runner in Views.WorkItemRunner,
      on: runner.id == wanted.id,
      where: work_order.floor_id == ^floor_id,
      where:
        fragment(
          "(?, ?->>'value') IS DISTINCT FROM ('stopped', 'stopped')",
          wanted.value,
          runner.actual
        ),
      select: %{
        id: wanted.id,
        wanted: wanted,
        actual: runner.actual,
        supplying_station_id: station.id,
        station_name: station.name,
        profiles: station.profiles,
        profile_name: item.profile,
        image:
          fragment(
            "CASE WHEN json_typeof(? #> '{docker,image}') = 'string' THEN ? #>> '{docker,image}' END",
            revision.runtime,
            revision.runtime
          )
      }
  end

  defp run(row) do
    with {:ok, profile} <- Revisions.selected_profile(row.profiles, row.profile_name) do
      {:ok,
       %{
         work_item_id: to_string(row.id),
         supplying_station_id: row.supplying_station_id,
         station_name: row.station_name,
         profile: profile,
         wanted: Views.WorkItemWanted.wanted(row.wanted),
         actual: row.actual,
         image: row.image
       }}
    end
  end

  def park_runner(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :park, work_item_id),
         do: Runners.park(item)
  end

  def clear_parked(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :clear_parked, work_item_id),
         do: Runners.clear_parked(item)
  end

  def report_actual(scope, work_item_id, attrs) do
    with :ok <- Policy.authorize(scope, :report_actual),
         {:ok, item} <- find_runner_item(work_item_id),
         {:ok, facts} <- RunnerReport.actual(attrs),
         {:ok, row} <- Runners.report_actual(item, facts),
         {:ok, _runner} <-
           RunnerStream.execute(item.id, &Runner.report_actual(&1, actual_params(item, row))),
         do: {:ok, Runners.get(item)}
  end

  def report_session(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :report_session, work_item_id),
         {:ok, facts, output} <- RunnerReport.session(attrs),
         {:ok, row} <- Runners.report_session(item, facts, output),
         {:ok, _runner} <-
           RunnerStream.execute(item.id, &Runner.report_session(&1, session_params(item, row))),
         do: {:ok, Runners.get(item)}
  end

  def retry_runner(scope, work_item_id, attrs) do
    with {:ok, params} <- Params.retry_runner(attrs),
         {:ok, item} <- authorize_runner(scope, :retry_runner, work_item_id) do
      {params, texts} =
        params
        |> Map.merge(%{
          work_order_id: item.work_order_id,
          retried_by_user_id: UseCases.WorkItems.user_id(scope),
          work_item_state: item.state,
          at: DateTime.utc_now()
        })
        |> Text.refer(item.work_order_id, [:reason])

      RunnerStream.execute(item.id, &Runner.retry(&1, params), [&Text.insert(&1, &2, texts)])
    end
  end

  defp actual_params(item, %{actual: actual}) do
    %{
      value: actual["value"],
      crashes: actual["crashes"],
      reason: actual["reason"],
      run: actual["run"],
      work_item_state: item.state
    }
  end

  defp session_params(item, %{session: session}) do
    {:ok, since, _offset} = DateTime.from_iso8601(session["since"])

    %{
      status: session["status"],
      reason: session["reason"],
      since: since,
      run: session["run"],
      work_item_state: item.state
    }
  end

  def mint_runner_token(scope, work_item_id, attrs) do
    with :ok <- Policy.authorize(scope, :mint_runner_token),
         {:ok, item} <- find_runner_item(work_item_id),
         {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive),
         do: RunnerTokens.mint(item, run)
  end

  defdelegate authenticate_runner_token(token), to: RunnerTokens, as: :authenticate

  def revoke_runner_token(scope, token) do
    case Policy.authorize(scope, :revoke_runner_token) do
      :ok -> RunnerTokens.revoke(token)
      {:error, :forbidden} -> {:error, :not_found}
    end
  end

  def append_transcript(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :append_transcript, work_item_id),
         do: Transcripts.append(item, scope.station_id, attrs)
  end

  def read_transcript(scope, work_item_id, requested_attempt) do
    with {:ok, item} <- find_runner_item(work_item_id),
         :ok <- Policy.authorize(scope, :read_transcript),
         do: Transcripts.read(item.id, requested_attempt)
  end

  def get_approval_claim(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :read_approval_claim, work_item_id),
         do: Approvals.get_claim(item)
  end

  def claim_approvals(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :claim_approvals, work_item_id),
         do: Approvals.claim(scope, item, attrs)
  end

  def release_approvals(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :release_approvals, work_item_id),
         do: Approvals.release(item, attrs)
  end

  def raise_approval_request(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :raise_approval_request, work_item_id),
         do: Approvals.raise_request(scope, item, attrs)
  end

  def get_runner_approval_request(scope, work_item_id, id, params) do
    with {:ok, item} <- authorize_runner(scope, :read_approval_request, work_item_id),
         do: Approvals.get_request(item, id, params)
  end

  def close_approval_request(scope, work_item_id, id, attrs) do
    with {:ok, item} <- authorize_runner(scope, :close_approval_request, work_item_id),
         do: Approvals.close_request(item, id, attrs)
  end

  def record_untranslatable_permission(scope, work_item_id, attrs) do
    with {:ok, item} <-
           authorize_runner(scope, :record_untranslatable_permission, work_item_id),
         do: Approvals.record_untranslatable(item, attrs)
  end

  def approval_revision(scope, work_item_id) do
    with {:ok, item} <- authorize_runner(scope, :read_approval_revision, work_item_id),
         do: Approvals.revision(item)
  end

  def list_approval_requests(scope, page),
    do: Approvals.list_waiting(answerable_requests(scope), page)

  def get_approval_request(scope, id), do: Approvals.get(answerable_requests(scope), id)

  def answer_approval_request(scope, id, attrs),
    do: Approvals.answer(answerable_requests(scope), UseCases.WorkItems.user_id(scope), id, attrs)

  defp answerable_requests(scope), do: Approvals.answerable(scope)

  defp authorize_runner(scope, action, work_item_id) do
    with {:ok, item} <- find_runner_item(work_item_id),
         :ok <- Policy.authorize(scope, action, item),
         do: {:ok, item}
  end

  defp find_runner_item(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         %{} = item <-
           Repo.one(
             from item in Views.WorkItem,
               where: item.id == ^id,
               select:
                 map(item, [
                   :id,
                   :work_order_id,
                   :parent_id,
                   :station_id,
                   :customer_station_id,
                   :state,
                   :attempt
                 ])
           ) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  defp existing_floor(floor_id) do
    with {:ok, id} <- Input.parse_uuid(floor_id),
         true <- Floors.floor_exists?(id) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end
end
