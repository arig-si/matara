defmodule Matara.TypedId do
  @moduledoc false
  use Ecto.ParameterizedType

  alias Matara.Ids

  @impl true
  def init(opts), do: %{prefix: Keyword.fetch!(opts, :prefix), type: :uuid}

  @impl true
  def type(%{type: type}), do: type

  @impl true
  def cast(nil, _params), do: {:ok, nil}
  def cast(value, %{prefix: prefix}), do: Ids.parse(value, prefix)

  @impl true
  def dump(nil, _dumper, _params), do: {:ok, nil}

  def dump(value, dumper, params) do
    with {:ok, id} <- cast(value, params), do: TypeID.dump(id, dumper, params)
  end

  @impl true
  defdelegate load(data, loader, params), to: TypeID

  @impl true
  def embed_as(_format, _params), do: :self

  @impl true
  def equal?(term1, term2, _params), do: term1 == term2
end
