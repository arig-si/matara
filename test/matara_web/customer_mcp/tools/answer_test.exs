defmodule MataraWeb.CustomerMcp.Tools.AnswerTest do
  use Matara.DataCase, async: true

  alias Anubis.Server.Frame
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Ids
  alias MataraWeb.CustomerMcp.Tools.Answer

  setup do
    owner = user(:owner)
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Deliveries"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})

    [_lead, helper] =
      for name <- ["lead", "helper"] do
        attrs = %{"group_id" => group.id, "name" => name}
        assert {:ok, station} = ByID.create_station(owner, revision, attrs)
        station
      end

    %{owner: owner, submitter: user(:member), floor: floor, helper: helper}
  end

  test "a delegated root Ask goes to the submitter and accepts their full answer", ctx do
    customer = user(:viewer)
    root = submit(ctx, %{"customer_id" => customer.subject_id})
    ask_id = ask(runner(root), root)
    answer = "  Use the signed release.\nSecond line."

    for user <- [customer, user(:member), user(:admin)] do
      assert %{isError: true, structured_content: %{code: :forbidden}} =
               execute(user, ask_id, answer)
    end

    assert_answered(ctx.submitter, ask_id, answer)

    assert %{isError: true, structured_content: %{code: :rule, message: message}} =
             execute(ctx.submitter, ask_id, "Replacement answer")

    assert message == "Ask #{ask_id} is answered. You can only answer an open Ask."
  end

  test "the User's current role decides, and a Viewer or an Owner can answer", ctx do
    root = submit(ctx)
    runner = runner(root)
    first = ask(runner, root)
    second = ask(runner, root)
    ctx.submitter.user |> change(role: :viewer) |> Repo.update!()
    ctx.owner.user |> change(role: :member) |> Repo.update!()

    assert_answered(ctx.submitter, first, "Reply from the Viewer.")

    assert %{isError: true, structured_content: %{code: :forbidden}} =
             execute(ctx.owner, second, "Reply from a former Owner.")

    assert_answered(user(:owner), second, "Reply from the Owner.")
  end

  test "even an Owner cannot answer an open Station-addressed Ask", ctx do
    root = submit(ctx)
    lead = runner(root)

    assert {:ok, child} =
             Work.create_child(lead, root, %{
               "supplying_station_id" => ctx.helper.id,
               "title" => "Check the notes",
               "request" => "Verify the release notes.",
               "budget_nano" => 20
             })

    child = to_string(child.id)
    ask_id = ask(runner(child), child)

    assert %{isError: true, structured_content: %{code: :forbidden}} =
             execute(ctx.owner, ask_id, "Branch A")
  end

  test "an answer Work refuses is a tool error", ctx do
    ask_id = to_string(Ids.new_ask_id())

    for answer <- ["", String.duplicate("x", 20_001), "bad\0answer"] do
      assert %{
               isError: true,
               structured_content: %{code: :invalid_input, fields: %{answer: [_]}}
             } = execute(ctx.owner, ask_id, answer)
    end

    assert %{isError: true, structured_content: %{code: :not_found}} =
             execute(ctx.owner, ask_id, "Reply")
  end

  defp execute(scope, ask_id, answer) do
    frame = Frame.new(%{current_scope: scope})
    params = %{ask_id: ask_id, answer: answer}
    assert {:reply, response, ^frame} = Answer.execute(params, frame)
    response
  end

  defp assert_answered(scope, ask_id, answer) do
    user_id = scope.subject_id

    assert %{isError: false, structured_content: receipt} = execute(scope, ask_id, answer)

    assert %{
             ask_id: ^ask_id,
             state: "answered",
             answer: ^answer,
             answered_by: %{kind: "user", id: ^user_id},
             answered_at: %DateTime{}
           } = receipt

    assert map_size(receipt) == 5
  end

  defp user(role), do: role |> AcceptanceFixtures.user() |> Accounts.scope_for_user()

  defp submit(ctx, extra \\ %{}) do
    attrs = %{
      "floor_id" => ctx.floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery.",
      "budget_nano" => 100
    }

    assert {:ok, work_order} = Work.submit_work_order(ctx.submitter, Map.merge(attrs, extra))
    to_string(work_order.root_work_item_id)
  end

  defp runner(item_id) do
    assert {:ok, %{token: token}} = mint_worker_token(item_id)
    assert {:ok, runner} = CrossContext.authenticate_token(token)
    assert {:ok, _item} = Work.act(runner, item_id, "commit", %{"understanding" => "Ready"})
    runner
  end

  defp ask(runner, item_id) do
    attrs = %{"text" => "Which release?", "wait" => false}
    assert {:ok, ask} = Work.post_ask(runner, item_id, attrs)
    to_string(ask.id)
  end
end
