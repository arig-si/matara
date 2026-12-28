defmodule Matara.Execution.ExtensionFailure do
  @moduledoc "Why an Extension did not give a Worker what it asked for, in words for the Worker."

  alias JSONRPC.Error

  def failed({:ok, _result}, identifier),
    do: {:error, {:failed, "Extension #{identifier} gave an answer Matara cannot read"}}

  def failed({:error, %Error{message: message}}, _identifier), do: {:error, {:failed, message}}

  def failed({:error, :timeout}, identifier),
    do: {:error, {:failed, "Extension #{identifier} did not answer in time"}}

  def failed({:error, :not_connected}, identifier),
    do: {:error, {:failed, "Extension #{identifier} is unavailable"}}

  def failed({:error, :too_large}, _identifier), do: {:error, {:failed, "The input is too large"}}
end
