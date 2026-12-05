defmodule Matara.Work.UseCases.Orders do
  import Ecto.Query

  alias Matara.{Input, Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.{Attachments, Order, Queries, Transaction, UseCases}

  @owner_fields [customer_id: :id, due_on: :iso_date]
  @owner_keys Keyword.keys(@owner_fields)

  def list_orders(scope, page) do
    with {:ok, filters} <-
           Input.parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]) do
      query = Queries.Orders.with_root(Queries.Orders.visible_orders(scope))

      query =
        if floor = filters[:floor_id],
          do: where(query, [_, _, r], r.floor_id == ^floor),
          else: query

      direction = if filters[:order] == "desc", do: :desc, else: :asc
      Page.paginate(query, :id, page, &Function.identity/1, :id, direction)
    end
  end

  def get_order(scope, order_id) do
    with {:ok, order} <- Queries.Orders.fetch_visible_order(scope, order_id) do
      {:ok, Order |> Queries.Orders.order_detail(order.id) |> Repo.one()}
    end
  end

  def get_order_snapshot(%Scope{kind: :person} = scope, order_id) do
    with {:ok, id} <- Input.parse_uuid(order_id),
         order when not is_nil(order) <-
           scope
           |> Queries.Orders.visible_orders()
           |> Queries.Orders.order_detail(id)
           |> select_merge([_order, root], %{
             root: %{
               station_id: root.station_id,
               profile: root.profile,
               attempt: root.attempt,
               commitment: root.commitment,
               result: root.result,
               returned_attempt: root.returned_attempt
             },
             push_back_count: root.push_back_count
           })
           |> Repo.one() do
      {:ok, order}
    else
      _ -> {:error, :not_found}
    end
  end

  def submit_order(scope, attrs) do
    with :ok <- authorize(scope, :submit_order),
         {:ok, values} <-
           Input.parse_input(
             attrs,
             [floor_id: :id, revision_id: :id, customer_email: {:nonempty_string, 160}] ++
               @owner_fields,
             [:revision_id, :customer_email | @owner_keys]
           ),
         {:ok, values} <- resolve_customer(scope, values) do
      Transaction.run(scope, "submitted", fn ->
        with {:ok, %{floor_id: floor_id, revision_id: revision_id, station_id: station_id}} <-
               Revisions.freeze_for_order(scope, values.floor_id, Map.get(values, :revision_id)),
             :ok <- Revisions.check_extension_references(revision_id),
             :ok <- Revisions.check_secret_references(floor_id, revision_id),
             {:ok, item_values} <-
               UseCases.Items.item_attrs(scope, attrs, revision_id, floor_id, station_id),
             {:ok, order} <-
               %Order{
                 revision_id: revision_id,
                 submitted_by_user_id: scope.subject_id
               }
               |> Order.owner_changeset(values)
               |> Repo.insert(),
             {:ok, root} <- UseCases.Items.insert_item(order, nil, item_values),
             {:ok, order} <-
               order |> Ecto.Changeset.change(root_item_id: root.id) |> Repo.update() do
          data = %{
            budget_nano: root.budget_nano,
            profile: root.profile,
            customer_id: order.customer_id,
            due_on: owner_event_value(order.due_on),
            to_state: root.state,
            target_station_id: root.station_id
          }

          data = Map.merge(data, Attachments.history_detail(floor_id, root.attachments))

          {:ok, order, Queries.Orders.project_order(order.id), [root], data}
        end
      end)
    end
  end

  defp resolve_customer(_scope, %{customer_email: email, customer_id: id})
       when not is_nil(email) and not is_nil(id),
       do: Input.invalid_input(:customer_email, "give either customer_email or customer_id")

  defp resolve_customer(scope, %{customer_email: email} = values) when is_binary(email) do
    case Matara.Accounts.get_person_by_email(scope, email) do
      {:ok, person} ->
        {:ok, Map.put(values, :customer_id, person.id)}

      {:error, :not_found} ->
        Input.invalid_input(:customer_email, "must identify a visible person")
    end
  end

  defp resolve_customer(_scope, values), do: {:ok, values}

  defp owner_event_value(%Date{} = date), do: Date.to_iso8601(date)
  defp owner_event_value(value), do: value

  defp authorize(%Scope{kind: :person, role: :owner}, :submit_order), do: :ok
  defp authorize(%Scope{kind: :person, role: :admin}, :submit_order), do: :ok
  defp authorize(%Scope{kind: :person, role: :member}, :submit_order), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
