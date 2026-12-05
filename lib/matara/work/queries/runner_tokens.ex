defmodule Matara.Work.Queries.RunnerTokens do
  import Ecto.Query

  alias Matara.Repo
  alias Matara.Access.{AccessToken, Scope, Tokens}
  alias Matara.Work.Item

  def authenticate_runner_token(%AccessToken{kind: :runner} = token) do
    with {:error, :not_found} <- token_scope(token), do: {:error, :unauthenticated}
  end

  def refresh_runner_scope(%Scope{kind: :runner, token_id: token_id, subject_id: subject_id})
      when not is_nil(token_id) do
    case Tokens.get(token_id) do
      %AccessToken{kind: :runner, subject_id: ^subject_id} = token -> token_scope(token)
      _ -> {:error, :not_found}
    end
  end

  def refresh_runner_scope(_scope), do: {:error, :not_found}

  defp token_scope(%AccessToken{subject_id: item_id, id: token_id, run: run}) do
    case station_id(item_id) do
      {:ok, station_id} ->
        {:ok,
         %Scope{
           kind: :runner,
           subject_id: item_id,
           station_id: station_id,
           token_id: token_id,
           run: run
         }}

      error ->
        error
    end
  end

  defp station_id(item_id) do
    item =
      Repo.one(
        from item in Item,
          where: item.id == ^item_id,
          select: map(item, [:state, :wanted, :station_id])
      )

    with %{station_id: station_id} <- item,
         true <- within_lifetime?(item) do
      {:ok, station_id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp within_lifetime?(item) do
    if Item.final?(item) do
      with %{"value" => "stopped", "since" => since} when is_binary(since) <- item.wanted,
           {:ok, stopped_at, _offset} <- DateTime.from_iso8601(since) do
        DateTime.before?(DateTime.utc_now(), DateTime.add(stopped_at, 1, :hour))
      else
        _ -> false
      end
    else
      true
    end
  end
end
