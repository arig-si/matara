defmodule MataraWeb.Rest.Controller do
  use MataraWeb, :controller

  alias Matara.{Accounts, CrossContext, Floors, Revisions}
  alias Matara.Access.{AccessToken, Scope}
  alias Matara.Accounts.{RuntimePrincipal, UserPrincipal}
  alias Matara.Extensions
  alias Matara.Input
  alias Matara.Work
  alias Matara.Work.RunnerPrincipal
  alias MataraWeb.Rest.{Errors, Operations}
  alias MataraWeb.WorkJson

  action_fallback MataraWeb.Rest.FallbackController

  @work_id ~r/\A(wo|wi|ask)_[0-7][0-9a-hjkmnp-tv-z]{25}\z/

  plug :require_json_object
       when action not in [
              :browser_transcript,
              :set_secret,
              :create_station,
              :update_station,
              :report_session
            ]

  defdelegate open_api_operation(action), to: Operations, as: :operation

  def action(conn, _opts) do
    with {:ok, path} <- path_params(conn.path_params) do
      params = Map.merge(conn.query_params, path)
      apply(__MODULE__, action_name(conn), [conn, conn.assigns.current_scope, params])
    else
      {:error, field} -> Errors.invalid(conn, %{field => ["is invalid"]})
    end
  end

  def list_people(conn, scope, page),
    do: respond(conn, Accounts.list_people(scope, page_params(page)))

  def create_person(conn, scope, _params),
    do: respond(conn, Accounts.create_person(scope, conn.body_params), :created)

  def get_person(conn, scope, %{id: id}), do: respond(conn, Accounts.get_person(scope, id))

  def issue_token(conn, scope, _params),
    do: respond(conn, Accounts.issue_token(scope, conn.body_params), :created)

  def revoke_token(conn, scope, %{id: id}) do
    case CrossContext.revoke_token(scope, id) do
      {:error, :forbidden} = error -> error
      {:error, _reason} -> {:error, :not_found}
      {:ok, token} -> respond(conn, token_json(token))
    end
  end

  def mint_runner_token(conn, scope, %{id: id}),
    do: respond(conn, Work.mint_runner_token(scope, id, conn.body_params), :created)

  def list_floors(conn, scope, page),
    do: respond(conn, CrossContext.list_floors(scope, page_params(page)))

  def create_floor(conn, scope, _params),
    do: respond(conn, CrossContext.create_floor(scope, conn.body_params), :created)

  def rename_floor(conn, scope, %{id: id}),
    do: respond(conn, CrossContext.rename_floor(scope, id, conn.body_params))

  def delete_floor(conn, scope, %{id: id}),
    do: respond(conn, CrossContext.delete_floor(scope, id))

  def list_extensions(conn, scope, params),
    do: respond(conn, Extensions.list(scope, page_params(params)))

  def register_extension(conn, scope, _params),
    do:
      respond(conn, Extensions.register(scope, conn.path_params["identifier"], conn.body_params))

  def delete_extension(conn, scope, _params),
    do: respond(conn, Extensions.delete(scope, conn.path_params["identifier"]))

  def list_extension_references(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_extension_references(scope, id, page_params(params)))

  def list_secrets(conn, scope, %{id: id} = params),
    do: respond(conn, Floors.list_secrets(scope, id, page_params(params)))

  def set_secret(conn, %Scope{kind: :person, role: :owner} = scope, %{id: id}) do
    with [header | _] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _params} <- Plug.Conn.Utils.content_type(header) do
      case read_body(conn) do
        {:ok, body, conn} -> write_secret(conn, scope, id, body)
        {:more, _body, conn} -> Errors.request_too_large(conn)
        {:error, _reason} -> Errors.bad_request(conn)
      end
    else
      _ -> Errors.invalid(conn, %{request: ["requires a JSON object"]})
    end
  end

  def set_secret(conn, _scope, _params), do: Errors.context(conn, :forbidden)

  def delete_secret(conn, scope, %{id: id}),
    do: respond(conn, Floors.delete_secret(scope, id, conn.path_params["name"]))

  def list_secret_references(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_secret_references(scope, id, page_params(params)))

  def list_runs(conn, scope, %{id: id} = params),
    do: respond(conn, Work.list_runs(scope, id, page_params(params)))

  def report_heartbeat(conn, scope, %{id: id}),
    do: respond(conn, Work.report_heartbeats(scope, id, conn.body_params))

  def list_revisions(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_revisions(scope, id, page_params(params)))

  def update_revision(conn, scope, %{id: id}),
    do: respond(conn, Revisions.update_revision(scope, id, conn.body_params))

  def fork_revision(conn, scope, %{id: id}),
    do: respond(conn, Revisions.fork_revision(scope, id), :created)

  def list_groups(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_groups(scope, id, page_params(params)))

  def create_group(conn, scope, %{id: id}),
    do: respond(conn, Revisions.create_group(scope, id, conn.body_params), :created)

  def update_group(conn, scope, %{id: id}),
    do: respond(conn, Revisions.update_group(scope, id, conn.body_params))

  def delete_group(conn, scope, %{id: id}),
    do: respond(conn, Revisions.delete_group(scope, id))

  def list_stations(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_stations(scope, id, page_params(params)))

  def create_station(conn, scope, %{id: id}) do
    with_private_body(conn, fn conn, attrs ->
      respond(conn, Revisions.create_station(scope, id, attrs), :created)
    end)
  end

  def update_station(conn, scope, %{id: id}) do
    with_private_body(conn, fn conn, attrs ->
      respond(conn, Revisions.update_station(scope, id, attrs))
    end)
  end

  def delete_station(conn, scope, %{id: id}),
    do: respond(conn, Revisions.delete_station(scope, id))

  def list_orders(conn, scope, page) do
    page = Map.take(page, ~w(after limit floor_id order))
    respond(conn, map_page(Work.list_work_orders(scope, page), &WorkJson.work_order/1))
  end

  def submit_order(conn, scope, _params) do
    with {:ok, submitted} <- Work.submit_work_order(scope, conn.body_params),
         {:ok, work_order} <- Work.get_work_order(scope, submitted.id),
         do: respond(conn, {:ok, WorkJson.work_order(work_order)}, :created)
  end

  def get_order(conn, scope, %{id: id}) do
    with {:ok, found} <- CrossContext.get_order(scope, id),
         do: respond(conn, {:ok, WorkJson.work_order_detail(found)})
  end

  def list_items(conn, scope, %{id: id} = params) do
    respond(
      conn,
      map_page(
        CrossContext.list_items(scope, id, page_params(params)),
        &WorkJson.work_item_list_entry(&1, scope)
      )
    )
  end

  def get_item(conn, scope, %{id: id}) do
    with {:ok, found} <- CrossContext.get_item(scope, id),
         do: respond(conn, {:ok, WorkJson.work_item_detail(found, scope)})
  end

  def station_setup(conn, scope, %{id: id}), do: respond(conn, Revisions.station_setup(scope, id))

  def agent_view(conn, scope, %{id: id}) do
    with {:ok, view} <- Work.get_runner_bootstrap(scope, id) do
      attachments = Enum.map(view.attachments, &agent_attachment(&1, id))

      conn
      |> put_resp_header("cache-control", "no-store")
      |> json(%{data: %{WorkJson.agent_view(view) | attachments: attachments}})
    end
  end

  defp agent_attachment(%{label: label, file: file}, id) do
    file
    |> Map.put(:label, label)
    |> Map.put(:url, ~p"/rest/v1/items/#{id}/attachments/#{file.sha256}")
  end

  defp agent_attachment(%{label: label, url: url}, _id) do
    %{label: label, url: url, size: nil, sha256: nil, media_type: nil}
  end

  def read_inbox(conn, scope, %{id: id}) do
    with {:ok, inbox} <- Work.read_inbox(scope, id) do
      entries = Enum.map(inbox.entries, &%{seq: &1.position, text: &1.text})
      respond(conn, {:ok, %{inbox | entries: entries}})
    end
  end

  def runner_heartbeat(conn, scope, %{id: id}),
    do: respond_runner(conn, Work.report_heartbeat(scope, id, conn.body_params))

  def park_runner(conn, scope, %{id: id}) do
    with {:ok, _runner} <- Work.park_runner(scope, id), do: send_resp(conn, 204, "")
  end

  def list_children(conn, scope, %{id: id} = params),
    do:
      respond(
        conn,
        map_page(Work.list_children(scope, id, page_params(params)), &WorkJson.child/1)
      )

  def create_child(conn, scope, %{id: id}) do
    with {:ok, child} <- Work.create_child(scope, id, conn.body_params),
         do: respond(conn, {:ok, WorkJson.work_item(child)}, :created)
  end

  def act(conn, scope, %{id: id, action: action}) do
    with {:ok, item} <- Work.act(scope, id, action, conn.body_params),
         {:ok, extra} <- act_extra(scope, id, action),
         do: respond(conn, {:ok, Map.merge(WorkJson.work_item(item), extra)})
  end

  defp act_extra(scope, id, "push_back") do
    with {:ok, view} <- Work.get_runner_view(scope, id),
         do: {:ok, %{handoff_rounds: view.handoff_rounds}}
  end

  defp act_extra(_scope, _id, _action), do: {:ok, %{}}

  def report_actual(conn, scope, %{id: id}),
    do: respond_runner(conn, Work.report_actual(scope, id, conn.body_params))

  def report_session(conn, scope, %{id: id}) do
    with_private_body(conn, fn conn, attrs ->
      respond_runner(conn, Work.report_session(scope, id, attrs))
    end)
  end

  def report_spend(conn, scope, %{id: id}) do
    with {:ok, _work_order} <- Work.report_spend(scope, id, conn.body_params),
         {:ok, item} <- Work.get_work_item(scope, id) do
      amount = conn.body_params["amount_nano"]

      receipt =
        item
        |> WorkJson.work_item()
        |> Map.merge(%{filed: amount != 0, amount_nano: amount, spend_report_id: nil})

      respond(conn, {:ok, receipt})
    end
  end

  def append_transcript(conn, scope, %{id: id}),
    do: respond(conn, Work.append_transcript(scope, id, conn.body_params))

  def read_transcript(conn, scope, %{id: id} = params) do
    with {:ok, body} <- Work.read_transcript(scope, id, params["attempt"]) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type("text/plain")
      |> send_resp(200, body)
    end
  end

  def browser_transcript(conn, scope, params), do: read_transcript(conn, scope, params)

  def list_asks(conn, scope, %{id: id}),
    do: respond(conn, map_page(Work.list_asks(scope, id, conn.query_params), &WorkJson.ask/1))

  def answer_ask(conn, scope, %{id: id}) do
    with {:ok, ask} <- Work.post_answer(scope, id, conn.body_params),
         do: respond(conn, {:ok, WorkJson.ask(ask)})
  end

  def list_approval_requests(conn, scope, _params),
    do: respond(conn, Work.list_approval_requests(scope, conn.query_params))

  def get_approval_request(conn, scope, %{id: id}),
    do: respond(conn, Work.get_approval_request(scope, id))

  def answer_approval_request(conn, scope, %{id: id}),
    do: respond(conn, Work.answer_approval_request(scope, id, conn.body_params))

  def get_approval_session(conn, scope, %{item_id: item_id}),
    do: respond(conn, Work.get_approval_claim(scope, item_id))

  def claim_approval_session(conn, scope, %{item_id: item_id}),
    do: respond(conn, Work.claim_approvals(scope, item_id, conn.body_params))

  def release_approval_session(conn, scope, %{item_id: item_id}) do
    with :ok <- Work.release_approvals(scope, item_id, conn.query_params) do
      send_resp(conn, :no_content, "")
    end
  end

  def raise_approval_request(conn, scope, %{item_id: item_id}) do
    case Work.raise_approval_request(scope, item_id, conn.body_params) do
      {:ok, :created, record} -> respond(conn, {:ok, record}, :created)
      {:ok, :existing, record} -> respond(conn, {:ok, record})
      {:error, _} = error -> error
    end
  end

  def record_approval_diagnostic(conn, scope, %{item_id: item_id, request_id: request_id}) do
    attrs = Map.put(conn.body_params, "request_id", request_id)

    with :ok <- Work.record_untranslatable_permission(scope, item_id, attrs) do
      send_resp(conn, :no_content, "")
    end
  end

  def get_runner_approval_request(conn, scope, %{item_id: item_id, id: id}),
    do: respond(conn, Work.get_runner_approval_request(scope, item_id, id, conn.query_params))

  def close_approval_request(conn, scope, %{item_id: item_id, id: id}),
    do: respond(conn, Work.close_approval_request(scope, item_id, id, conn.body_params))

  def list_events(conn, scope, %{id: id} = params) do
    page = Map.take(params, ~w(after before limit order kind))
    respond(conn, map_page(Work.list_history(scope, id, page), &WorkJson.history_entry/1))
  end

  defp map_page({:ok, page}, fun), do: {:ok, %{page | data: Enum.map(page.data, fun)}}
  defp map_page(error, _fun), do: error

  defp respond_runner(conn, {:ok, runner}), do: respond(conn, {:ok, WorkJson.runner(runner)})
  defp respond_runner(_conn, error), do: error

  defp path_params(%{"item_id" => text} = params) do
    with {:ok, item_id} <- path_id(text, :item_id),
         {:ok, other} <- path_params(Map.delete(params, "item_id")) do
      {:ok, Map.put(other, :item_id, item_id)}
    end
  end

  defp path_params(%{"request_id" => text}) do
    with {:ok, request_id} <- path_id(text, :request_id) do
      {:ok, %{request_id: request_id}}
    end
  end

  defp path_params(%{"id" => text} = params) do
    with {:ok, id} <- path_id(text, :id) do
      {:ok, %{id: id, action: params["action"]}}
    end
  end

  defp path_params(_params), do: {:ok, %{}}

  defp path_id(text, field) do
    case Input.parse_uuid(text) do
      {:ok, id} ->
        {:ok, id}

      :error ->
        if Regex.match?(@work_id, text), do: {:ok, text}, else: {:error, field}
    end
  end

  defp page_params(params), do: Map.take(params, ["after", "limit"])

  defp token_json(%AccessToken{id: id, principal: principal}) do
    with {:ok, parsed} <- parse_principal(principal),
         do: {:ok, Map.put(token_subject(parsed), :id, id)}
  end

  defp parse_principal(principal) do
    with {:error, _} <- UserPrincipal.from_principal(principal),
         {:error, _} <- Work.parse_runner_principal(principal),
         do: RuntimePrincipal.from_principal(principal)
  end

  defp token_subject(%UserPrincipal{user_id: id}), do: %{kind: :person, subject_id: id}

  defp token_subject(%RunnerPrincipal{item_id: item_id}),
    do: %{kind: :runner, subject_id: TypeID.uuid(item_id)}

  defp token_subject(%RuntimePrincipal{}), do: %{kind: :runtime, subject_id: nil}

  defp respond(conn, result, status \\ :ok)
  defp respond(conn, {:ok, %{data: _, next_after: _} = page}, :ok), do: json(conn, page)
  defp respond(conn, {:ok, data}, status), do: conn |> put_status(status) |> json(%{data: data})
  defp respond(_conn, {:error, _} = error, _status), do: error

  defp write_secret(conn, scope, id, body) do
    with {:ok, value} <- decode_secret(body),
         {:ok, metadata} <- Floors.set_secret(scope, id, conn.path_params["name"], value) do
      respond(conn, {:ok, metadata})
    else
      {:error, :invalid_secret_value} ->
        Errors.invalid(conn, %{value: ["requires one string value"]})

      {:error, :invalid_secret_json} ->
        Errors.bad_request(conn)

      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp decode_secret(<<>>), do: {:error, :invalid_secret_value}

  defp decode_secret(body) do
    # Preserve the actual number of fields, including repeated keys.
    object_finish = fn fields, acc -> {{:object, fields}, acc} end

    case JSON.decode(body, nil, object_finish: object_finish) do
      {{:object, [{"value", value}]}, nil, ""} when is_binary(value) -> {:ok, value}
      {_value, nil, ""} -> {:error, :invalid_secret_value}
      _result -> {:error, :invalid_secret_json}
    end
  end

  defp with_private_body(conn, action) do
    parsed = MataraWeb.Endpoint.parse_private_rest_body(conn)
    clean = %{parsed | params: conn.params, body_params: conn.body_params}

    cond do
      parsed.halted ->
        clean

      json_object?(parsed) ->
        case action.(clean, parsed.body_params) do
          {:error, reason} -> Errors.context(clean, reason)
          response -> response
        end

      true ->
        invalid_json_object(clean)
    end
  end

  defp require_json_object(conn, _opts) do
    if open_api_operation(action_name(conn)).requestBody && not json_object?(conn),
      do: invalid_json_object(conn),
      else: conn
  end

  defp json_object?(conn) do
    with [header | _] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _params} <- Plug.Conn.Utils.content_type(header) do
      not Map.get(conn.private, :rest_empty_json_body, false) and
        not Map.has_key?(conn.body_params, "_json")
    else
      _ -> false
    end
  end

  defp invalid_json_object(conn),
    do: conn |> Errors.invalid(%{request: ["requires a JSON object"]}) |> halt()
end
