defmodule Matara.Runtime.TranscriptsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.TranscriptPart
  alias Matara.Work

  @cap 64 * 1024 * 1024
  @cut ~s({"kind":"cut","reason":"transcript over 64 MB"}\n)

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Transcripts"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(work_order.root_work_item_id)

    %{
      owner: owner,
      member: member,
      viewer: viewer,
      work_order: work_order,
      root: root,
      station: station,
      supplier: worker_scope(root, station.id)
    }
  end

  defp append(ctx, jsonl, extra \\ %{}),
    do:
      Runtime.append_transcript(
        ctx.supplier,
        ctx.root,
        Map.merge(%{"turn" => 1, "jsonl" => jsonl}, extra)
      )

  defp read(ctx, attempt \\ nil) do
    {:ok, body} = Runtime.read_transcript(ctx.viewer, ctx.root, attempt)
    IO.iodata_to_binary(body)
  end

  defp rows, do: Repo.aggregate(TranscriptPart, :count)

  defp stored(ctx, jsonl, size) do
    Repo.insert!(%TranscriptPart{
      work_item_id: TypeID.from_string!(ctx.root),
      station_id: ctx.station.id,
      attempt: 1,
      turn: 0,
      jsonl: jsonl,
      size: size,
      created_at: DateTime.utc_now()
    })
  end

  defp version(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    length(recorded)
  end

  defp start_second_attempt(ctx) do
    {:ok, _} = Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Deliver"})
    {:ok, _} = Work.return_work_item(ctx.supplier, ctx.root, %{"result" => "Done"})
    {:ok, _} = Work.reject_work_item(ctx.member, ctx.root, %{"reason" => "Again"})
  end

  test "appends parts and reads them in order, appending no event", ctx do
    before = version(ctx.work_order)
    assert {:ok, receipt} = append(ctx, "one\n")
    assert {:ok, %{seq: later}} = append(ctx, "two\n", %{"turn" => 2})

    assert %{id: id, seq: seq, attempt: 1, turn: 1, size: 4, created_at: %DateTime{}} = receipt
    assert is_binary(id) and later > seq
    assert to_string(receipt.work_item_id) == ctx.root
    assert %{station_id: station_id} = Repo.get!(TranscriptPart, id)
    assert station_id == ctx.station.id

    assert read(ctx) == ~s({"kind":"attempt","attempt":1}\none\ntwo\n)
    assert read(ctx, "1") == "one\ntwo\n"
    assert read(ctx, "2") == ""
    assert version(ctx.work_order) == before
  end

  test "keeps each part under its attempt", ctx do
    assert {:ok, _} = append(ctx, "one\n")
    start_second_attempt(ctx)

    assert {:ok, %{attempt: 1}} = append(ctx, "late\n", %{"attempt" => 1})
    assert {:ok, %{attempt: 2}} = append(ctx, "two\n")
    assert {:ok, %{attempt: 2}} = append(ctx, "beyond\n", %{"attempt" => 3})

    assert read(ctx) ==
             ~s({"kind":"attempt","attempt":1}\none\nlate\n) <>
               ~s({"kind":"attempt","attempt":2}\ntwo\nbeyond\n)

    assert read(ctx, "2") == "two\nbeyond\n"
  end

  test "stores a part of a file once", ctx do
    key = %{"file" => Ecto.UUID.generate(), "from" => 0}

    receipts =
      1..5
      |> Task.async_stream(fn _ -> append(ctx, "one\n", key) end)
      |> Enum.map(fn {:ok, {:ok, receipt}} -> receipt end)

    assert [%{size: 4}] = Enum.uniq(receipts)
    assert {:ok, _} = append(ctx, "two\n", %{key | "from" => 4})
    assert read(ctx, "1") == "one\ntwo\n"
  end

  test "keeps the part that reaches the limit, ends with the cut and drops later ones", ctx do
    stored(ctx, "head\n", @cap - 4)
    key = %{"file" => Ecto.UUID.generate(), "from" => 0}

    assert {:ok, %{size: 4} = last} = append(ctx, "end\n", key)
    assert {:ok, %{id: nil, seq: 0, size: 0, attempt: 1, turn: 1}} = append(ctx, "more\n")
    assert {:ok, ^last} = append(ctx, "end\n", key)

    assert rows() == 2
    assert read(ctx, "1") == "head\nend\n" <> @cut
  end

  test "ends every read with the cut, after any parts stored past the limit", ctx do
    stored(ctx, "head\n", @cap - 4)
    start_second_attempt(ctx)
    assert {:ok, _} = append(ctx, "end\n")
    stored(ctx, "raced\n", 6)

    assert read(ctx) ==
             ~s({"kind":"attempt","attempt":1}\nhead\nraced\n) <>
               ~s({"kind":"attempt","attempt":2}\nend\n) <> @cut

    assert read(ctx, "1") == "head\nraced\n" <> @cut
    assert read(ctx, "2") == "end\n" <> @cut
  end

  test "refuses a part that does not hold what a part must", ctx do
    for {attrs, field} <- [
          {%{"jsonl" => "{}\n"}, :turn},
          {%{"turn" => -1, "jsonl" => "{}\n"}, :turn},
          {%{"turn" => 1}, :jsonl},
          {%{"turn" => 1, "jsonl" => ""}, :jsonl},
          {%{"turn" => 1, "jsonl" => String.duplicate("a", 1024 * 1024 + 1)}, :jsonl},
          {%{"turn" => 1, "jsonl" => "{}\n", "file" => Ecto.UUID.generate()}, :from},
          {%{"turn" => 1, "jsonl" => "{}\n", "file" => "nope", "from" => 0}, :file},
          {%{"turn" => 1, "jsonl" => "{}\n", "from" => 0}, :file}
        ] do
      assert {:error, changeset} = Runtime.append_transcript(ctx.supplier, ctx.root, attrs)
      assert Map.has_key?(errors_on(changeset), field)
    end

    assert rows() == 0
    assert {:ok, %{size: 1_048_576}} = append(ctx, String.duplicate("a", 1024 * 1024))
  end

  test "lets only the Work Item's runner append and only users read", ctx do
    part = %{"turn" => 1, "jsonl" => "{}\n"}
    runtime = %Scope{kind: :runtime}

    for scope <- [ctx.owner, ctx.member, runtime, stranger_scope(ctx.root, nil, 2)] do
      assert {:error, {:forbidden, message}} = Runtime.append_transcript(scope, ctx.root, part)
      assert message =~ "append to the Transcript of it."
    end

    for scope <- [ctx.owner, ctx.member, ctx.viewer],
        do: assert({:ok, []} = Runtime.read_transcript(scope, ctx.root, nil))

    for scope <- [ctx.supplier, runtime] do
      assert {:error, {:forbidden, message}} = Runtime.read_transcript(scope, ctx.root, nil)
      assert message == "Only a user can read the Transcript of Work Item #{ctx.root}."
    end

    assert {:error, :not_found} = Runtime.append_transcript(ctx.supplier, "nope", part)
    assert {:error, :not_found} = Runtime.read_transcript(ctx.owner, "nope", nil)
    assert {:error, changeset} = Runtime.read_transcript(ctx.owner, ctx.root, "0")
    assert %{attempt: _} = errors_on(changeset)
  end
end
