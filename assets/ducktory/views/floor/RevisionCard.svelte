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
  import { Card, CardSection, LinkMenu, NodeTree, SecondaryText, SectionHeading } from '../../design-system'
  import { patch } from '../shared/links'
  import DefaultMark from './DefaultMark.svelte'
  import RevisionMarks from './RevisionMarks.svelte'
  import { toTree } from './shape'

  let { revision, onMore }: { revision: RevisionCardProps; onMore: () => void } = $props()

  const choices = $derived(revision.choices.map((choice) => ({ ...choice, link: patch(choice.href) })))
</script>

<Card id="floor-revision">
  <SectionHeading title="Revision {revision.number}" titleId="floor-revision-title">
    {#snippet marks()}
      <RevisionMarks frozen={revision.frozen} />
      {#if revision.isDefault}<DefaultMark />{/if}
    {/snippet}
    {#snippet actions()}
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
    {/snippet}
  </SectionHeading>

  <CardSection title="Shape">
    {#if revision.shape}
      <NodeTree tree={toTree(revision.shape)} />
    {:else}
      <SecondaryText>This Revision has no Stations.</SecondaryText>
    {/if}
  </CardSection>
</Card>
