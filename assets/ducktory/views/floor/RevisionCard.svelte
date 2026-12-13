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
  import { Card, CardTitle, LinkMenu, NodeTree, SecondaryText, SectionHeading, Separator } from '../../design-system'
  import { patch } from '../shared/links'
  import DefaultMark from './DefaultMark.svelte'
  import RevisionMarks from './RevisionMarks.svelte'
  import { toTree } from './shape'

  let { revision, onMore }: { revision: RevisionCardProps; onMore: () => void } = $props()

  const choices = $derived(revision.choices.map((choice) => ({ ...choice, link: patch(choice.href) })))
</script>

<Card id="floor-revision" class="wrap-anywhere" aria-labelledby="floor-revision-title">
  <header class="flex flex-wrap items-center justify-between gap-3">
    <div class="flex flex-wrap items-center gap-2">
      <SectionHeading id="floor-revision-title">Revision {revision.number}</SectionHeading>
      <RevisionMarks frozen={revision.frozen} />
      {#if revision.isDefault}<DefaultMark />{/if}
    </div>
    <nav aria-label="Revisions">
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
    </nav>
  </header>

  <section id="floor-shape" aria-labelledby="floor-shape-title" class="flex flex-col gap-3">
    <Separator />
    <CardTitle id="floor-shape-title">Shape</CardTitle>
    {#if revision.shape}
      <NodeTree tree={toTree(revision.shape)} />
    {:else}
      <SecondaryText id="floor-stations-none">This Revision has no Stations.</SecondaryText>
    {/if}
  </section>
</Card>
