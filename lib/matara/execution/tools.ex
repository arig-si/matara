defmodule Matara.Execution.Tools do
  @moduledoc "The tools an agent is given: a name, a description and an input schema each."

  @callback list() :: [{name :: String.t(), description :: String.t(), schema :: map()}]
  @callback call(name :: String.t(), scope :: struct(), args :: map()) ::
              {:ok, String.t()} | {:error, term()}
end
