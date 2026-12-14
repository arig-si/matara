<script lang="ts" module>
  import type { ShapeGroup } from './shape'

  export interface RevisionChoice {
    id: string
    number: number
    frozen: boolean
    isDefault: boolean
    current: boolean
    href: string
  }

  export interface RevisionCardProps {
    number: number
    frozen: boolean
    isDefault: boolean
    choices: RevisionChoice[]
    more: boolean
    shape: ShapeGroup | null
  }
</script>

<script lang="ts">
  import { Card, CardSection, InlineStack, LinkMenu, NodeTree, SecondaryText, SectionHeading } from '../../design-system'
  import { patch } from '../shared/links'
  import DefaultMark from './DefaultMark.svelte'
  import RevisionMarks from './RevisionMarks.svelte'
  import { toTree } from './shape'

  let { revision, openStationId, onMore }: { revision: RevisionCardProps; openStationId: string | null; onMore: () => void } = $props()

  const choices = $derived(revision.choices.map((choice) => ({ ...choice, link: patch(choice.href) })))
</script>

<Card id="floor-revision">
  <InlineStack element="header" justify="between">
    <InlineStack gap="small">
      <SectionHeading id="floor-revision-title">Revision {revision.number}</SectionHeading>
      <RevisionMarks frozen={revision.frozen} />
      {#if revision.isDefault}<DefaultMark />{/if}
    </InlineStack>
    <LinkMenu
      label="Switch Revision"
      items={choices}
      more={revision.more ? { label: 'Show older Revisions', onSelect: onMore } : undefined}
    >
      {#snippet item(choice)}
        <RevisionMarks frozen={choice.frozen} />
        <span>{choice.number}</span>
        {#if choice.isDefault}<DefaultMark />{/if}
      {/snippet}
    </LinkMenu>
  </InlineStack>

  <CardSection title="Shape">
    {#if revision.shape}
      <NodeTree tree={toTree(revision.shape, openStationId)} />
    {:else}
      <SecondaryText>This Revision has no Stations.</SecondaryText>
    {/if}
  </CardSection>
</Card>
