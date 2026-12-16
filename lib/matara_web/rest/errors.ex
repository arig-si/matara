defmodule MataraWeb.Rest.Errors do
  @moduledoc false
  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn

  def invalid(conn, fields), do: conn |> put_status(422) |> json(%{errors: fields})

  def bad_request(conn), do: detail(conn, 400, "Malformed request")
  def not_acceptable(conn), do: detail(conn, 406, "Only application/json is available")
  def request_too_large(conn), do: detail(conn, 413, "Request body too large")

  def context(conn, :unauthenticated) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> detail(401, message(:unauthenticated))
  end

  def context(conn, :forbidden), do: detail(conn, 403, message(:forbidden))
  def context(conn, {:forbidden, _} = reason), do: detail(conn, 403, message(reason))
  def context(conn, :not_found), do: detail(conn, 404, message(:not_found))
  def context(conn, :conflict), do: detail(conn, 409, message(:conflict))
  def context(conn, {:rule, _} = reason), do: detail(conn, 409, message(reason))

  def context(conn, reason) when reason in [:timeout, :subscriber_not_running],
    do: detail(conn, 503, message(reason))

  def context(conn, %Ecto.Changeset{} = changeset), do: invalid(conn, changeset_fields(changeset))

  def message(:unauthenticated), do: "Authentication required"
  def message(:forbidden), do: "Forbidden"
  def message(:not_found), do: "Not found"
  def message(:conflict), do: "Conflict"

  def message(reason) when reason in [:timeout, :subscriber_not_running],
    do: "Not ready yet. Try again."

  def message({:forbidden, message}) when is_binary(message), do: message
  def message({:rule, message}) when is_binary(message), do: message
  def message(message) when is_binary(message), do: message

  def message(%Ecto.Changeset{} = changeset) do
    changeset |> changeset_fields() |> error_messages() |> Enum.join(", ")
  end

  def tool_message(%Ecto.Changeset{} = changeset) do
    {field, [reason | _]} = changeset |> changeset_fields() |> Enum.min_by(&elem(&1, 0))
    {_message, opts} = Keyword.fetch!(changeset.errors, field)

    reason =
      if opts[:validation] == :cast and opts[:type] == :string,
        do: "must be a string",
        else: reason

    field =
      opts[:path] ||
        %{regarding_id: "regarding", budget_nano: "budget", delta_nano: "amount"}[field] || field

    end_sentence("#{field} #{reason}")
  end

  def tool_message(reason), do: reason |> message() |> end_sentence()

  defp end_sentence(text) do
    if String.ends_with?(text, "."), do: text, else: text <> "."
  end

  def changeset_fields_with_paths(changeset) do
    {with_paths, other} = Enum.split_with(changeset.errors, fn {_, {_, opts}} -> opts[:path] end)

    paths =
      Enum.group_by(with_paths, fn {_, {_, opts}} -> opts[:path] end, fn {_, error} ->
        interpolate_error(error)
      end)

    Map.merge(changeset_fields(%{changeset | errors: other}), paths, fn _, left, right ->
      left ++ right
    end)
  end

  defp changeset_fields(changeset) do
    fields = Ecto.Changeset.traverse_errors(changeset, &interpolate_error/1)
    Map.new(fields, fn {field, messages} -> {field, error_messages(messages)} end)
  end

  defp interpolate_error({message, opts}) do
    Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
      opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
    end)
  end

  defp error_messages(messages) when is_list(messages),
    do: Enum.flat_map(messages, &error_messages/1)

  defp error_messages(message) when is_binary(message), do: [message]

  defp error_messages(fields) when is_map(fields) do
    fields
    |> Enum.sort()
    |> Enum.flat_map(fn {field, messages} ->
      Enum.map(error_messages(messages), &"#{field} #{&1}")
    end)
  end

  defp detail(conn, status, message),
    do: conn |> put_status(status) |> json(%{errors: %{detail: message}})
end
