defmodule Matara.CustomerMcp.Store do
  @moduledoc false

  import Ecto.Query

  alias Matara.CustomerMcp.{TaskRow, WaitSupervisor}
  alias Matara.Repo

  @timeout 4_000
  @batch_size 64
  @lease_seconds 10

  def now(at \\ nil)

  def now(nil) do
    case config(:clock) do
      nil ->
        %{rows: [[now]]} =
          Repo.query!("SELECT clock_timestamp()", [], timeout: @timeout)

        now

      clock ->
        now(clock.())
    end
  end

  def now(%DateTime{} = at) do
    at |> DateTime.to_unix(:microsecond) |> DateTime.from_unix!(:microsecond)
  end

  def transaction(fun, isolation \\ :repeatable_read, attempts \\ 3) do
    Repo.transact(
      fn ->
        if config(:isolation) != :sandbox do
          if isolation == :repeatable_read do
            Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
          end

          Repo.query!("SET LOCAL statement_timeout = '3s'")
        end

        fun.()
      end,
      timeout: @timeout
    )
  rescue
    error in Postgrex.Error ->
      case error.postgres do
        %{code: code}
        when code in [:serialization_failure, :deadlock_detected] and attempts > 1 ->
          Process.sleep(Enum.random(5..25))
          transaction(fun, isolation, attempts - 1)

        _ ->
          {:error, :internal}
      end

    DBConnection.ConnectionError ->
      {:error, :internal}
  end

  def claim(at) do
    transaction(
      fn ->
        now = now(at)

        due =
          from task in TaskRow,
            where:
              task.status == "working" and task.expires_at > ^now and
                (is_nil(task.lease_until) or task.lease_until <= ^now),
            order_by: [asc_nulls_first: task.lease_until, asc: task.id],
            limit: @batch_size,
            lock: "FOR UPDATE SKIP LOCKED",
            select: task.id

        # Evaluate the locked batch once for the entire UPDATE, including with
        # plans that rescan a join input.
        query =
          from(task in TaskRow,
            join: id in "due",
            on: id.id == task.id,
            update: [
              set: [lease_id: fragment("gen_random_uuid()"), lease_until: ^lease_end(now)]
            ],
            select: task
          )
          |> with_cte("due", as: ^due, materialized: true)

        {_, tasks} = Repo.update_all(query, [], timeout: @timeout)
        {:ok, tasks}
      end,
      :read_committed
    )
  end

  def purge(at) do
    transaction(
      fn ->
        now = now(at)

        expired =
          from task in TaskRow,
            where: task.expires_at <= ^now,
            order_by: [asc: task.expires_at, asc: task.id],
            limit: @batch_size,
            lock: "FOR UPDATE SKIP LOCKED",
            select: task.id

        query =
          from(task in TaskRow,
            where: task.id in subquery(from(id in "expired", select: id.id))
          )
          |> with_cte("expired", as: ^expired, materialized: true)

        {count, _} = Repo.delete_all(query)
        {:ok, count}
      end,
      :read_committed
    )
  end

  def rate_limit(person_id, class, limit) do
    seconds = DateTime.to_unix(now())
    minute = Integer.floor_div(seconds, 60)

    case Repo.query!(
           """
           INSERT INTO customer_mcp_rates AS rate (person_id, class, minute, calls)
           VALUES ($1::text::uuid, $2, $3, 1)
           ON CONFLICT (person_id, class) DO UPDATE SET
             minute = EXCLUDED.minute,
             calls = CASE WHEN EXCLUDED.minute > rate.minute THEN 1 ELSE rate.calls + 1 END
           WHERE EXCLUDED.minute > rate.minute
              OR (EXCLUDED.minute = rate.minute AND rate.calls < $4)
           RETURNING calls
           """,
           [person_id, class, minute, limit],
           timeout: @timeout
         ) do
      %{num_rows: 1} -> :ok
      %{num_rows: 0} -> {:error, {:rate_limited, 60 - Integer.mod(seconds, 60)}}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :internal}
  end

  def lock_admission(person_id) do
    Repo.insert_all(
      "customer_mcp_admissions",
      [%{person_id: Ecto.UUID.dump!(person_id)}],
      conflict_target: [:person_id],
      on_conflict: {:replace, [:person_id]}
    )

    :ok
  end

  def lease_end(now), do: DateTime.add(now, @lease_seconds, :second)

  defp config(key), do: Application.get_env(:matara, WaitSupervisor, [])[key]
end
