defmodule Matara.Work.ApprovalSession do
  @moduledoc false
  use Matara.Schema

  import Ecto.Query
  alias Matara.Repo
  alias Matara.Work.{Item, Input}

  # A session owns approvals only while its epoch matches the Work Item.
  # Keep retired and rejected IDs so a fenced process cannot claim again.
  schema "approval_sessions" do
    field :item_id, :binary_id
    field :runner_session_id, :binary_id
    field :epoch, :integer
    field :token_id, :binary_id
    field :attempt, :integer
    field :run, :integer
  end

  @ended ~w(stopped crashed image_incompatible)

  def parse_query_run(%{"run" => raw} = params) do
    case Input.parse_counter(raw, 0..Input.max_bigint()) do
      {:ok, run} -> {:ok, Map.put(params, "run", run)}
      :error -> Input.invalid(:run, "must be a nonnegative whole number")
    end
  end

  def parse_query_run(params), do: {:ok, params}

  def current(item),
    do: Repo.get_by(__MODULE__, item_id: item.id, epoch: item.approval_epoch)

  def owned_items(order) do
    from item in Item,
      join: session in __MODULE__,
      on: session.item_id == item.id and session.epoch == item.approval_epoch,
      where: item.order_id == ^order.id,
      select: item
  end

  def claim(scope, item, %{run: run, runner_session_id: id, expected_epoch: expected}) do
    case Repo.get_by(__MODULE__, item_id: item.id, runner_session_id: id) do
      %{epoch: epoch, attempt: attempt, token_id: token_id, run: ^run} = session
      when epoch == item.approval_epoch and epoch == expected + 1 and
             attempt == item.attempt and token_id == scope.token_id ->
        {:existing, receipt(session)}

      nil when expected == item.approval_epoch ->
        updated = advance(item)
        session = insert_claim(scope, item, id, run, updated.approval_epoch)
        {:claimed, receipt(session)}

      nil ->
        insert_claim(scope, item, id, run, nil)
        {:fenced, replaced()}

      _ ->
        replaced()
    end
  end

  defp insert_claim(scope, item, id, run, epoch) do
    Repo.insert!(%__MODULE__{
      item_id: item.id,
      runner_session_id: id,
      epoch: epoch,
      token_id: scope.token_id,
      attempt: item.attempt,
      run: run
    })
  end

  defp receipt(session), do: Map.take(session, [:run, :runner_session_id, :epoch])

  def advance(item) do
    changes = [approval_epoch: item.approval_epoch + 1]

    changes =
      if match?(%{"status" => "waiting", "waiting_for" => "approval"}, item.session),
        do: Keyword.put(changes, :session, nil),
        else: changes

    item |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  def open(order, item) do
    cond do
      Repo.exists?(
        from root in Item,
          where: root.id == ^order.root_item_id and root.state in ^Item.final_states()
      ) ->
        {:error, {:rule, "Work Order ended"}}

      Item.final?(item) ->
        {:error, {:rule, "Work Item ended"}}

      true ->
        :ok
    end
  end

  def eligible_run(item, run, phase) do
    actual_run = get_in(item.actual, ["run"]) || 0
    value = get_in(item.actual, ["value"])

    cond do
      run < actual_run or (run == actual_run and value in @ended) ->
        {:error, {:rule, "Approval run ended"}}

      run > actual_run or (phase == :claim and value in ["waiting", "suspended"]) ->
        {:error, {:rule, "Approval run is not running yet"}}

      true ->
        :ok
    end
  end

  def verify(scope, order, item, %{run: run, runner_session_id: id}) do
    with :ok <- open(order, item),
         :ok <- eligible_run(item, run, :owned),
         %{run: ^run, runner_session_id: ^id, token_id: token_id, attempt: attempt}
         when token_id == scope.token_id and attempt == item.attempt <- current(item) do
      :ok
    else
      {:error, _} = error -> error
      _ -> replaced()
    end
  end

  def verify_request(order, item, request) do
    with :ok <- open(order, item),
         :ok <- eligible_run(item, request.run, :owned),
         %{run: run, runner_session_id: id, attempt: attempt}
         when run == request.run and id == request.runner_session_id and
                attempt == request.attempt and attempt == item.attempt <- current(item) do
      :ok
    else
      _ -> {:error, {:rule, "ApprovalRequest closed: session lost"}}
    end
  end

  def run_ended?(before, after_item) do
    previous = before.actual || %{}
    actual = after_item.actual || %{}

    before.attempt != after_item.attempt or
      Map.get(previous, "run", 0) < Map.get(actual, "run", 0) or
      (previous["value"] not in @ended and actual["value"] in @ended)
  end

  defp replaced, do: {:error, {:rule, "Approval session was replaced"}}
end
