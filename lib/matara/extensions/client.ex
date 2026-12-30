defmodule Matara.Extensions.Client do
  @moduledoc false

  alias JSONRPC.Error
  alias Matara.Extensions.Connections
  alias Matara.Extensions.Connections.Connection
  alias Matara.Extensions.Connections.Manager

  def request(identifier, method, params, timeout, connection_manager \\ Manager) do
    with {:ok, connection} <- Connections.connection(connection_manager, identifier),
         do: Connection.request(connection, method, params, timeout)
  end

  def notify(identifier, method, params, connection_manager \\ Manager) do
    with {:ok, connection} <- Connections.connection(connection_manager, identifier),
         do: Connection.notify(connection, method, params)
  end

  def failed({:ok, _result}, identifier),
    do: {:error, {:failed, "Extension #{identifier} gave an answer Matara cannot read"}}

  def failed({:error, %Error{message: message}}, _identifier), do: {:error, {:failed, message}}

  def failed({:error, :timeout}, identifier),
    do: {:error, {:failed, "Extension #{identifier} did not answer in time"}}

  def failed({:error, :not_connected}, identifier),
    do: {:error, {:failed, "Extension #{identifier} is unavailable"}}

  def failed({:error, :too_large}, _identifier), do: {:error, {:failed, "The input is too large"}}
end
