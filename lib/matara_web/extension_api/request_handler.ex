defmodule MataraWeb.ExtensionAPI.RequestHandler do
  @moduledoc "The methods an Extension can call on Matara."

  @callback methods() :: [String.t()]
  @callback handle_request(identifier :: String.t(), method :: String.t(), params :: term()) ::
              {:ok, result :: term()}
              | {:error, code :: integer(), message :: String.t()}
              | {:error, code :: integer(), message :: String.t(), data :: term()}
end
