defmodule Matara.WorkbenchProviders.Ids do
  @moduledoc false

  def workbench_provider_prefix, do: "wprv"

  def parse_workbench_provider_id(%TypeID{} = id), do: check_prefix(id)

  def parse_workbench_provider_id(value) when is_binary(value) do
    with {:ok, id} <- TypeID.from_string(value), do: check_prefix(id)
  end

  def parse_workbench_provider_id(_value), do: :error

  defp check_prefix(id) do
    if TypeID.prefix(id) == workbench_provider_prefix(), do: {:ok, id}, else: :error
  end
end
