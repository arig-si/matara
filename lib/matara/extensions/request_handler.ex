defmodule Matara.Extensions.RequestHandler do
  @moduledoc "What a context implements to answer a method that an Extension calls."

  @callback handle_request(identifier :: String.t(), method :: String.t(), params :: term()) ::
              {:ok, result :: term()}
              | {:error, code :: integer(), message :: String.t()}
              | {:error, code :: integer(), message :: String.t(), data :: term()}
end
