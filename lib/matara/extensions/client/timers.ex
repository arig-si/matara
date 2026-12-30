defmodule Matara.Extensions.Client.Timers do
  @moduledoc false

  alias JSONRPC.Error
  alias Matara.Extensions.Client

  @answer_timeout to_timeout(second: 10)

  def fire(identifier, timer_id, at, payload) do
    params = %{timerId: timer_id, at: at, payload: payload}

    case Client.request(identifier, "timer/fired", params, @answer_timeout) do
      {:ok, _result} -> :ok
      {:error, %Error{code: code}} -> {:error, {:answered_with_error, code}}
      error -> error
    end
  end
end
