defmodule Matara.Execution.Tools do
  @moduledoc "The tools an agent is given: a name, a description and an input schema each."

  @callback list() :: [{name :: String.t(), description :: String.t(), schema :: map()}]
  @callback call(name :: String.t(), scope :: struct(), args :: map()) ::
              {:ok, String.t()} | {:error, term()}

  def list, do: module().list()
  def call(name, scope, args), do: module().call(name, scope, args)

  defp module, do: Application.fetch_env!(:matara, :execution_tools)
end
