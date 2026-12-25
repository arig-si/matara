# Run with mix run priv/repo/seeds.exs in development.
if Mix.env() == :dev do
  defmodule Matara.DevelopmentSeed do
    @moduledoc false
    import Ecto.Query

    alias Matara.Access.Scope
    alias Matara.Accounts
    alias Matara.Accounts.User
    alias Matara.CrossContext
    alias Matara.Execution.WorkerScope
    alias Matara.Floors.Floor
    alias Matara.Ids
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
      owner = Accounts.scope_for_user(seed_user())

      {order_id, action} =
        case existing_order(owner.subject_id) do
          nil -> {create_order(owner), "Created"}
          id -> {id, "Reused"}
        end

      IO.puts("""
      #{action} development Work Order: #{@title}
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
          |> User.confirm_changeset(%{confirmed_at: DateTime.utc_now(:second)})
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
          Revisions.create_station(owner, %{
            "revision_id" => revision,
            "group_id" => group.id,
            "name" => name,
            "title" => title,
            "position" => position
          })
      end

      order =
        owner
        |> Work.submit_work_order(%{
          "floor_id" => floor.id,
          "title" => @title,
          "request" =>
            "Prepare a website with a getting-started guide and a searchable reference.",
          "budget_nano" => nano(4_000)
        })
        |> projected()

      root = worker(order.root_work_item_id)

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

      Enum.each(children, &create_child(root, &1))

      {:ok, _work_order, _version} =
        Work.post_ask(root, root.subject_id, %{
          "text" => "Which hostname should the documentation website use?",
          "wait" => false
        })

      order.id
    end

    defp create_child(root, {supplier, title, budget, spent, outcome}) do
      child = %{id: to_string(Ids.new_work_item_id()), title: title}

      root
      |> Work.create_child_work_item(root.subject_id, %{
        "id" => child.id,
        "supplier" => supplier,
        "title" => title,
        "request" => title <> ".",
        "budget_nano" => nano(budget)
      })
      |> projected()

      case outcome do
        :handoff -> :ok
        :cancel -> act(root, child.id, "cancel", %{"reason" => "Use the first search index."})
        _ -> work_child(root, child, spent, outcome)
      end
    end

    defp work_child(root, child, spent, outcome) do
      supplier = worker(child.id)

      if outcome == :push_back do
        act(supplier, child.id, "push_back", %{
          "reasons" => "Please provide the deployment hostname."
        })
      else
        act(supplier, child.id, "commit", %{
          "understanding" => "I will #{String.downcase(child.title)}."
        })

        spend(supplier, spent)
        finish_child(outcome, root, supplier)
      end
    end

    defp finish_child(:work, _root, _supplier), do: :ok

    defp finish_child(:hold, _root, supplier) do
      supplier
      |> Work.raise_blocker(supplier.subject_id, %{
        "reason" => "agent_exited",
        "detail" => "The agent exited."
      })
      |> projected()
    end

    defp finish_child(outcome, root, supplier) when outcome in [:return, :accept, :revise] do
      id = supplier.subject_id
      act(supplier, id, "return", %{"result" => "The requested changes are complete."})

      if outcome == :revise do
        act(root, id, "reject", %{"reason" => "Include links to the guide in the navigation."})
        act(supplier, id, "return", %{"result" => "Added links to the guide in the navigation."})
      end

      if outcome in [:accept, :revise], do: act(root, id, "accept", %{})
    end

    defp worker(item_id) do
      worker = WorkerScope.dumped_principal(item_id)
      Scope.system() |> Work.assign_worker(to_string(item_id), worker) |> projected()
      WorkerScope.scope(item_id)
    end

    defp act(scope, id, action, attrs) do
      {:ok, _} = CrossContext.act_on_item(scope, id, action, attrs)
    end

    defp spend(scope, cents) do
      scope
      |> Work.report_spend(scope.subject_id, %{"amount_nano" => nano(cents)})
      |> projected()
    end

    defp projected({:ok, work_order, version}) do
      :ok = Work.await_work_items(work_order.id, version)
      work_order
    end

    defp nano(cents), do: cents * 10_000_000
  end

  Matara.DevelopmentSeed.run()
end
