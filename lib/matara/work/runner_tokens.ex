defmodule Matara.Work.RunnerTokens do
  @moduledoc """
  The tokens of the runners of Work Items, kept in `access_tokens`. A token
  names one Work Item and one Run, and stays valid until it is revoked, or
  until one hour after its Work Item ended. Refreshing a runner's scope reads
  its token again, under the same lifetime. Revoking a token closes the waiting
  ApprovalRequests its Run raised. No lock is taken and no event is
  appended: a token minted at the instant its Work Item ends expires with the
  others, because the lifetime is checked each time it is used.
  """

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Access.{AccessToken, Scope, Tokens}
  alias Matara.Work.{Approvals, History}
  alias Matara.Work.{Ids, WorkItemState}
  alias Matara.Work.Views.WorkItem

  @ended_states WorkItemState.ended_strings()

  def mint(%{state: state} = item, _run) when state in @ended_states do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{state}. You can only mint a runner token while it is " <>
        "in_handoff or pushed_back or in_work or paused or in_review."}}
  end

  def mint(item, run),
    do: Tokens.insert(%AccessToken{kind: :runner, subject_id: TypeID.uuid(item.id), run: run})

  def authenticate(%AccessToken{kind: :runner} = token) do
    item_id = work_item_id(token)

    case Repo.one(
           from item in WorkItem,
             where: item.id == ^item_id,
             select: map(item, [:state, :station_id, :ended_at])
         ) do
      %{} = item ->
        if within_lifetime?(item),
          do: {:ok, scope(token, item_id, item)},
          else: {:error, :unauthenticated}

      nil ->
        {:error, :unauthenticated}
    end
  end

  def refresh(%Scope{kind: :runner, token_id: token_id, subject_id: subject_id})
      when not is_nil(token_id) do
    with %AccessToken{kind: :runner} = token <- Tokens.get(token_id),
         true <- to_string(work_item_id(token)) == subject_id,
         {:ok, scope} <- authenticate(token) do
      {:ok, scope}
    else
      _ -> {:error, :not_found}
    end
  end

  def refresh(_scope), do: {:error, :not_found}

  def revoke(%AccessToken{kind: :runner} = token) do
    item_id = work_item_id(token)

    with true <- Repo.exists?(from item in WorkItem, where: item.id == ^item_id),
         {:ok, {deleted, closed}} <-
           Repo.transact(fn ->
             with {:ok, deleted} <- Tokens.delete(token.id),
                  do: {:ok, {deleted, Approvals.close_run(item_id, token.run)}}
           end) do
      Tokens.notify_revoked(deleted.id)

      for work_order_id <- Enum.uniq(Enum.map(closed, & &1.work_order_id)),
          do: History.notify(work_order_id)

      {:ok, deleted}
    else
      _ -> {:error, :not_found}
    end
  end

  defp work_item_id(token), do: TypeID.from_uuid!(Ids.work_item_prefix(), token.subject_id)

  defp within_lifetime?(%{state: state, ended_at: ended_at}) when state in @ended_states,
    do:
      not is_nil(ended_at) and
        DateTime.before?(DateTime.utc_now(), DateTime.add(ended_at, 1, :hour))

  defp within_lifetime?(_item), do: true

  defp scope(token, item_id, item) do
    %Scope{
      kind: :runner,
      subject_id: to_string(item_id),
      station_id: item.station_id,
      token_id: token.id,
      run: token.run
    }
  end
end
