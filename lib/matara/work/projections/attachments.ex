defmodule Matara.Work.Projections.Attachments do
  @moduledoc false

  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkItemAttachment

  def projection do
    %Projection{
      name: "work_item_attachments",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &WorkItemAttachment.project/2
    }
  end
end
