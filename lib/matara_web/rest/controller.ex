defmodule MataraWeb.Rest.Controller do
  @moduledoc """
  What the REST controllers share. Each action receives the connection, the
  caller's scope and the parsed path parameters merged into the query. With
  `scope: false`, as in the Runtime API, an action receives no scope.
  """

  import Phoenix.Controller, only: [action_name: 1, controller_module: 1, json: 2]
  import Plug.Conn

  alias Matara.Input
  alias MataraWeb.Rest.Errors

  @work_id ~r/\A(wo|wi|ask)_[0-7][0-9a-hjkmnp-tv-z]{25}\z/

  defmacro __using__(opts) do
    scope? = Keyword.get(opts, :scope, true)

    quote do
      use MataraWeb, :controller

      import MataraWeb.Rest.Controller,
        only: [
          respond: 2,
          respond: 3,
          page_params: 1,
          require_json_object: 2,
          with_private_body: 2
        ]

      action_fallback MataraWeb.Rest.V1.FallbackController

      def action(conn, _opts),
        do: MataraWeb.Rest.Controller.dispatch(conn, __MODULE__, unquote(scope?))

      defoverridable action: 2
    end
  end

  def dispatch(conn, controller, scope?) do
    case path_params(conn.path_params) do
      {:ok, path} ->
        params = Map.merge(conn.query_params, path)
        caller = if scope?, do: [conn.assigns.current_scope], else: []
        apply(controller, action_name(conn), [conn | caller] ++ [params])

      {:error, field} ->
        Errors.invalid(conn, %{field => ["is invalid"]})
    end
  end

  def respond(conn, result, status \\ :ok)
  def respond(conn, {:ok, %{data: _, next_after: _} = page}, :ok), do: json(conn, page)
  def respond(conn, {:ok, data}, status), do: conn |> put_status(status) |> json(%{data: data})
  def respond(_conn, {:error, _} = error, _status), do: error

  def page_params(params), do: Map.take(params, ["after", "limit"])

  def require_json_object(conn, _opts) do
    if controller_module(conn).open_api_operation(action_name(conn)).requestBody &&
         not json_object?(conn),
       do: invalid_json_object(conn),
       else: conn
  end

  def with_private_body(conn, action) do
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
end
