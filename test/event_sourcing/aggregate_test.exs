defmodule EventSourcing.AggregateTest do
  use Matara.DataCase, async: true

  alias Ecto.Multi
  alias EventSourcing.Aggregate
  alias EventSourcing.EventData

  @counter %Aggregate{
    initial: 0,
    apply: &__MODULE__.add/2,
    encode: &__MODULE__.encode/1,
    decode: &__MODULE__.decode/1
  }

  def add(total, {:added, n}), do: total + n
  def encode({:added, n}), do: %EventData{event_type: "counter.added", data: %{"n" => n}}
  def decode(%{event_type: "counter.added", data: %{"n" => n}}), do: {:added, n}

  setup do
    {:ok, partition_id} = EventSourcing.create_partition("aggregate-test")
    %{opts: [partition_id: partition_id, stream_type: "counter"]}
  end

  defp add_events(numbers), do: fn _total -> {:ok, Enum.map(numbers, &{:added, &1})} end

  describe "rebuild/2" do
    test "starts from the initial state at version 0 for a stream that does not exist" do
      assert {0, 0} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "folds the stream's events and gives the version it read", %{opts: opts} do
      {:ok, 3} =
        EventSourcing.append("counter-1", :no_stream, Enum.map(1..3, &encode({:added, &1})), opts)

      assert {6, 3} = EventSourcing.rebuild("counter-1", @counter)
    end
  end

  describe "execute/4" do
    test "passes the state to the action, appends its events and returns the new state",
         %{opts: opts} do
      assert {:ok, 3} = EventSourcing.execute("counter-1", @counter, add_events([1, 2]), opts)

      action = fn total -> {:ok, [{:added, total * 10}]} end
      assert {:ok, 33} = EventSourcing.execute("counter-1", @counter, action, opts)
      assert {33, 3} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "returns the action's refusal and appends nothing", %{opts: opts} do
      refuse = fn _total -> {:error, {:conflict, "no"}} end

      assert {:error, {:conflict, "no"}} =
               EventSourcing.execute("counter-1", @counter, refuse, opts)

      assert {0, 0} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "appends nothing when the action decides no events", %{opts: opts} do
      assert {:ok, 0} = EventSourcing.execute("counter-1", @counter, add_events([]), opts)
      assert {0, 0} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "refuses to append after the stream moved past the version it read", %{opts: opts} do
      racing = fn total ->
        {:ok, 1} = EventSourcing.append("counter-1", :any, [encode({:added, 5})], opts)
        {:ok, [{:added, total + 1}]}
      end

      assert {:error, :wrong_expected_version} =
               EventSourcing.execute("counter-1", @counter, racing, opts)

      assert {5, 1} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "decides again on the rebuilt state, up to the attempts it is given", %{opts: opts} do
      racing = fn total ->
        if total < 10,
          do: {:ok, _} = EventSourcing.append("counter-1", :any, [encode({:added, 5})], opts)

        {:ok, [{:added, total + 1}]}
      end

      assert {:ok, 21} =
               EventSourcing.execute(
                 "counter-1",
                 @counter,
                 racing,
                 Keyword.put(opts, :attempts, 3)
               )

      assert {21, 3} = EventSourcing.rebuild("counter-1", @counter)

      always_racing = fn total ->
        {:ok, _} = EventSourcing.append("counter-2", :any, [encode({:added, 1})], opts)
        {:ok, [{:added, total}]}
      end

      assert {:error, :wrong_expected_version} =
               EventSourcing.execute(
                 "counter-2",
                 @counter,
                 always_racing,
                 Keyword.put(opts, :attempts, 3)
               )

      assert {3, 3} = EventSourcing.rebuild("counter-2", @counter)
    end
  end

  describe "execute/4 with projections" do
    setup %{opts: opts} do
      Repo.query!("CREATE TEMPORARY TABLE counter_view (n integer NOT NULL)")
      %{opts: Keyword.put(opts, :projections, [&project_added/2])}
    end

    def project_added(multi, {:added, n}) do
      Multi.run(multi, {:counter_view, n}, fn repo, changes ->
        if Enum.any?(changes, &match?({{:event_store, _, _}, _}, &1)),
          do: {:error, :projected_after_append},
          else: insert_seen(repo, n)
      end)
    end

    defp insert_seen(_repo, n) when n < 0, do: {:error, :negative}

    defp insert_seen(repo, n) do
      repo.query!("INSERT INTO counter_view (n) VALUES ($1)", [n])
      {:ok, n}
    end

    defp seen, do: List.flatten(Repo.query!("SELECT n FROM counter_view ORDER BY n").rows)

    test "writes each event's projection before the append, in the same transaction",
         %{opts: opts} do
      assert {:ok, 3} = EventSourcing.execute("counter-1", @counter, add_events([1, 2]), opts)
      assert seen() == [1, 2]
      assert {3, 2} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "rolls the projections back when the append is refused", %{opts: opts} do
      racing = fn total ->
        {:ok, 1} = EventSourcing.append("counter-1", :any, [encode({:added, 5})], opts)
        {:ok, [{:added, total + 1}]}
      end

      assert {:error, :wrong_expected_version} =
               EventSourcing.execute("counter-1", @counter, racing, opts)

      assert seen() == []
    end

    test "appends nothing when a projection fails", %{opts: opts} do
      assert {:error, :negative} =
               EventSourcing.execute("counter-1", @counter, add_events([1, -1]), opts)

      assert seen() == []
      assert {0, 0} = EventSourcing.rebuild("counter-1", @counter)
    end

    test "projects nothing when the action decides no events", %{opts: opts} do
      assert {:ok, 0} = EventSourcing.execute("counter-1", @counter, add_events([]), opts)
      assert seen() == []
    end
  end
end
