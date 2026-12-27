defmodule Matara.Execution.AcpClientType do
  @moduledoc false
  use Ecto.Type

  def type, do: :map

  def cast(%ACP2.Client{} = client), do: {:ok, client}
  def cast(_other), do: :error

  def load(stored), do: {:ok, Ecto.embedded_load(ACP2.Client, stored, :json)}

  def dump(%ACP2.Client{} = client), do: {:ok, Ecto.embedded_dump(client, :json)}
  def dump(_other), do: :error
end
