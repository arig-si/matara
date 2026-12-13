# Run with mix run priv/repo/seeds.exs in development.
if Mix.env() == :dev do
  defmodule Matara.DevelopmentSeed do
    @moduledoc false
    import Ecto.Query

    alias Matara.Accounts
    alias Matara.Accounts.User
    alias Matara.CrossContext
    alias Matara.Floors
    alias Matara.Floors.Floor
    alias Matara.Repo
    alias Matara.Revisions
    alias Matara.Work
    alias Matara.Work.Views.WorkItem
    alias Matara.Work.Views.WorkOrder

    @email "quack@pond.example"
    @password "matara-screen-preview"
    @floor "Product Development"
    @title "Prepare a documentation website"

    def run do
      {:ok, {order_id, created?}} =
        Repo.transact(fn ->
          # Serialize concurrent seed runs and roll back the entire fixture on failure.
          Repo.query!("SELECT pg_advisory_xact_lock($1)", [1_412_014])
          owner = Accounts.scope_for_user(seed_user())

          case existing_order(owner.subject_id) do
            nil -> {:ok, {create_order(owner), true}}
            id -> {:ok, {id, false}}
          end
        end)

      if created?, do: Floors.notify_change()

      IO.puts("""
      #{if created?, do: "Created", else: "Reused"} development Work Order: #{@title}
      Sign in at /users/log-in with #{@email} and password #{@password}
      Open the Work Order page at /orders/#{order_id}
      """)
    end

    defp seed_user do
      case Accounts.get_user_by_email(@email) do
        nil ->
          %User{role: :owner}
          |> User.email_changeset(%{email: @email})
          |> User.password_changeset(%{password: @password})
          |> User.confirm_changeset()
          |> Repo.insert!()

        %User{} = user ->
          if user.role == :owner and User.valid_password?(user, @password) do
            user
          else
            Mix.raise(
              "The development seed sign-in email is already in use. Use a fresh development database."
            )
          end
      end
    end

    defp existing_order(owner_id) do
      Repo.one(
        from order in WorkOrder,
          join: root in WorkItem,
          on: root.id == order.root_work_item_id,
          join: floor in Floor,
          on: floor.id == order.floor_id,
          where:
            order.submitted_by_user_id == ^owner_id and root.title == @title and
              floor.name == @floor,
          select: order.id
      )
    end

    defp create_order(owner) do
      {:ok, floor} = CrossContext.create_floor(owner, %{"name" => @floor})
      revision = floor.default_revision_id
      {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})

      # The first Station is the root.
      for {{name, title}, position} <-
            Enum.with_index([
              {"coordinator", "Coordinator"},
              {"build", "Build"},
              {"architecture", "Architecture"},
              {"documentation", "Documentation"},
              {"qa-design", "QA design"},
              {"ui-design", "UI design"},
              {"research", "Research"}
            ]) do
        {:ok, _} =
          Revisions.create_station(owner, revision, %{
            "group_id" => group.id,
            "name" => name,
            "title" => title,
            "position" => position
          })
      end

      {:ok, order} =
        Work.submit_work_order(owner, %{
          "floor_id" => floor.id,
          "title" => @title,
          "request" =>
            "Prepare a website with a getting-started guide and a searchable reference.",
          "budget_nano" => nano(4_000)
        })

      {:ok, %{token: token}} = Accounts.issue_runtime_token(@email)
      {:ok, runtime} = CrossContext.authenticate_token(token)
      root = runner(runtime, order.root_work_item_id)

      act(root, root.subject_id, "commit", %{
        "understanding" =>
          "I will plan the site structure, assign the implementation, and reserve part of the budget for revisions."
      })

      spend(root, 150)

      children = [
        {"architecture", "Plan the site structure", 300, 138, :accept},
        {"build", "Set up the static site generator", 400, 180, :accept},
        {"build", "Build the reference navigation", 300, 102, :revise},
        {"build", "Index the reference pages", 300, 83, :hold},
        {"build", "Add examples to the getting-started guide", 250, 26, :return},
        {"build", "Add checks for broken links", 250, 11, :work},
        {"build", "Publish a preview build", 250, 0, :handoff},
        {"build", "Configure the deployment hostname", 200, 0, :push_back},
        {"build", "Check keyboard navigation", 25, 25, :work},
        {"build", "Prototype a second search index", 150, 0, :cancel}
      ]

      Enum.each(children, &create_child(root, runtime, owner, &1))

      {:ok, _} =
        Work.post_ask(root, root.subject_id, %{
          "text" => "Which hostname should the documentation website use?",
          "wait" => false
        })

      {:ok, _} = CrossContext.revoke_token(owner, root.token_id)
      {:ok, _} = CrossContext.revoke_token(owner, runtime.token_id)
      order.id
    end

    defp create_child(root, runtime, owner, {supplier, title, budget, spent, outcome}) do
      {:ok, child} =
        Work.create_child(root, root.subject_id, %{
          "supplier" => supplier,
          "title" => title,
          "request" => title <> ".",
          "budget_nano" => nano(budget)
        })

      case outcome do
        :handoff -> :ok
        :cancel -> act(root, child.id, "cancel", %{"reason" => "Use the first search index."})
        _ -> work_child(root, runtime, owner, child, spent, outcome)
      end
    end

    defp work_child(root, runtime, owner, child, spent, outcome) do
      supplier = runner(runtime, child.id)

      if outcome == :push_back do
        act(supplier, child.id, "push_back", %{
          "reasons" => "Please provide the deployment hostname."
        })
      else
        act(supplier, child.id, "commit", %{
          "understanding" => "I will #{String.downcase(child.title)}."
        })

        spend(supplier, spent)
        finish_child(outcome, root, supplier, runtime)
      end

      {:ok, _} = CrossContext.revoke_token(owner, supplier.token_id)
    end

    defp finish_child(:work, _root, _supplier, _runtime), do: :ok

    defp finish_child(:hold, _root, supplier, runtime) do
      {:ok, _} =
        Work.report_actual(runtime, supplier.subject_id, %{
          "value" => "crashed",
          "crashes" => 3
        })
    end

    defp finish_child(outcome, root, supplier, _runtime)
         when outcome in [:return, :accept, :revise] do
      id = supplier.subject_id
      act(supplier, id, "return", %{"result" => "The requested changes are complete."})

      if outcome == :revise do
        act(root, id, "reject", %{"reason" => "Include links to the guide in the navigation."})
        act(supplier, id, "return", %{"result" => "Added links to the guide in the navigation."})
      end

      if outcome in [:accept, :revise], do: act(root, id, "accept", %{})
    end

    defp runner(runtime, id) do
      {:ok, %{token: token}} = Work.mint_runner_token(runtime, id, %{"run" => 1})
      {:ok, scope} = CrossContext.authenticate_token(token)
      scope
    end

    defp act(scope, id, action, attrs) do
      {:ok, _} = Work.act(scope, id, action, attrs)
    end

    defp spend(scope, cents) do
      {:ok, _} = Work.report_spend(scope, scope.subject_id, %{"amount_nano" => nano(cents)})
    end

    defp nano(cents), do: cents * 10_000_000
  end

  Matara.DevelopmentSeed.run()
end
