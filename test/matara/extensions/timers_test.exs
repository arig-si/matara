defmodule Matara.Extensions.TimersTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Timers
  alias Matara.Extensions.Workers.FireTimer

  @identifier "com.example.timers"
  @other "com.example.timers-other"
  @unknown {:error, -32_013, "Unknown timer"}
  @invalid {:error, -32_602, "Invalid params"}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    register(owner, @identifier)
    register(owner, @other)
    %{owner: owner}
  end

  defp register(owner, identifier) do
    {:ok, _registered} =
      Extensions.register(owner, identifier, %{
        "title" => identifier,
        "websocket_url" => "ws://timers.example/matara"
      })
  end

  defp create(params, identifier \\ @identifier),
    do: Timers.handle_request(identifier, "timer/create", params)

  defp create!(identifier \\ @identifier) do
    {:ok, %{"timerId" => timer_id}} =
      create(%{"at" => "2099-01-01T12:00:00Z", "payload" => %{}}, identifier)

    timer_id
  end

  defp cancel(timer_id, identifier \\ @identifier),
    do: Timers.handle_request(identifier, "timer/cancel", %{"timerId" => timer_id})

  defp states, do: Oban.Job |> Matara.Repo.all() |> Enum.map(& &1.state) |> Enum.sort()

  describe "timer/create" do
    test "schedules the timer at its time and answers its ID" do
      payload = %{"workbenchId" => "wb_1", "repositories" => ["arig-si/matara"], "nul" => <<0>>}

      assert {:ok, %{"timerId" => "tmr_" <> _ = timer_id}} =
               create(%{"at" => "2099-01-01T12:00:00Z", "payload" => payload})

      assert [job] = all_enqueued(worker: FireTimer)
      assert job.scheduled_at == ~U[2099-01-01 12:00:00.000000Z]
      assert %{"timer_id" => ^timer_id, "identifier" => @identifier} = job.args
      assert JSON.decode!(job.args["payload"]) == payload
    end

    test "schedules a time already past for now" do
      before = DateTime.utc_now()

      assert {:ok, _result} = create(%{"at" => "2000-01-01T12:00:00Z", "payload" => %{}})

      assert [job] = all_enqueued(worker: FireTimer)
      assert DateTime.compare(job.scheduled_at, before) != :lt
    end

    test "refuses params that do not fit" do
      at = "2099-01-01T12:00:00Z"

      too_large = %{"a" => String.duplicate("x", 16_385 - byte_size(~s({"a":""})))}
      assert byte_size(JSON.encode!(too_large)) == 16_385

      for params <- [
            nil,
            %{"at" => at},
            %{"payload" => %{}},
            %{"at" => at, "payload" => []},
            %{"at" => "in 50 minutes", "payload" => %{}},
            %{"at" => "2099-01-01T12:00:00+02:00", "payload" => %{}},
            %{"at" => "2099-01-01T12:00:00", "payload" => %{}},
            %{"at" => at, "payload" => too_large}
          ] do
        assert create(params) == @invalid
      end

      assert all_enqueued(worker: FireTimer) == []
    end

    test "takes a payload of 16 KiB" do
      payload = %{"a" => String.duplicate("x", 16_384 - byte_size(~s({"a":""})))}

      assert {:ok, _result} = create(%{"at" => "2099-01-01T12:00:00Z", "payload" => payload})
    end
  end

  describe "timer/cancel" do
    test "cancels a timer once" do
      timer_id = create!()

      assert cancel(timer_id) == {:ok, %{}}
      assert states() == ["cancelled"]
      assert cancel(timer_id) == @unknown
    end

    test "cancels a timer that is being sent again" do
      timer_id = create!()
      Matara.Repo.update_all(Oban.Job, set: [state: "retryable"])

      assert cancel(timer_id) == {:ok, %{}}
    end

    test "does not know a fired, a foreign or a missing timer" do
      fired = create!()
      Matara.Repo.update_all(Oban.Job, set: [state: "completed"])
      foreign = create!(@other)

      assert cancel(fired) == @unknown
      assert cancel(foreign) == @unknown
      assert cancel("tmr_01kd5qrfm4f8ksy2ay7x1c9v3h") == @unknown
      assert states() == ["completed", "scheduled"]
    end

    test "refuses params that do not fit" do
      assert Timers.handle_request(@identifier, "timer/cancel", %{}) == @invalid
    end
  end

  test "answers Unknown timer to an ID that is not a timer's" do
    for timer_id <- ["", "tmr_", "wb_01kd5qrfm4f8ksy2ay7x1c9v3h", "tmr_" <> <<0>>, <<0>>] do
      assert cancel(timer_id) == @unknown
    end
  end

  test "deleting an Extension drops its timers and no other's", %{owner: owner} do
    create!()
    create!(@other)

    assert {:ok, _deleted} =
             Extensions.delete_extension(owner, Extensions.get_extension!(owner, @identifier))

    assert [%{args: %{"identifier" => @other}}] = all_enqueued(worker: FireTimer)
    assert states() == ["cancelled", "scheduled"]

    assert {:error, -32_603, "Internal error"} =
             create(%{"at" => "2099-01-01T12:00:00Z", "payload" => %{}})

    assert states() == ["cancelled", "scheduled"]
  end
end
