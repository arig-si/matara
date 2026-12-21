defmodule MataraWeb.Rest.Controller do
  @moduledoc """
  What the REST controllers share. Each action receives the connection, the
  caller's scope and the path parameters merged into the query.
  """

  import Phoenix.Controller, only: [action_name: 1, controller_module: 1, json: 2]
  import Plug.Conn

  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.ViewHelpers

  defmacro __using__(_opts) do
    quote do
      use MataraWeb, :controller

      import MataraWeb.Rest.Controller,
        only: [
          respond: 2,
          respond: 3,
          respond: 4,
          page_params: 1,
          require_json_object: 2,
          with_private_body: 2
        ]

      import MataraWeb.Rest.ViewHelpers, only: [as_data: 1, as_data: 2, as_page: 1, as_page: 2]

      action_fallback MataraWeb.Rest.V1.FallbackController

      def action(conn, _opts), do: MataraWeb.Rest.Controller.dispatch(conn, __MODULE__)

      defoverridable action: 2
    end
  end

  def dispatch(conn, controller) do
    params = Map.merge(conn.query_params, path_params(conn.path_params))
    apply(controller, action_name(conn), [conn, conn.assigns.current_scope, params])
  end

  def respond(conn, result, status \\ :ok)
  def respond(conn, {:ok, %{data: _, next_after: _} = page}, :ok), do: json(conn, page)
  def respond(conn, {:ok, data}, status), do: conn |> put_status(status) |> json(%{data: data})
  def respond(_conn, {:error, _} = error, _status), do: error

  def respond(conn, {:ok, %{data: _, next_after: _} = page}, :ok, response),
    do: json(conn, ViewHelpers.as_page(page, response))

  def respond(conn, {:ok, entity}, status, response),
    do: conn |> put_status(status) |> json(ViewHelpers.as_data(entity, response))

  def respond(_conn, {:error, _} = error, _status, _response), do: error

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

  defp path_params(params) do
    for key <- [:id, :item_id, :request_id, :action],
        value = params[Atom.to_string(key)],
        into: %{},
        do: {key, value}
  end
end
