<script lang="ts" module>
  import type { ExtensionReference, SecretReference } from './RevisionReferences.svelte'
  import type { Settings } from './RevisionSettings.svelte'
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
    settings: Settings
    skills: string[]
    secrets: SecretReference[]
    extensions: ExtensionReference[]
  }
</script>

<script lang="ts">
  import { Badge, Card, CardSection, InlineStack, LinkMenu, NodeTree, SecondaryText, SectionHeading } from '../../design-system'
  import { patch } from '../shared/links'
  import DefaultMark from './DefaultMark.svelte'
  import RevisionMarks from './RevisionMarks.svelte'
  import RevisionReferences from './RevisionReferences.svelte'
  import RevisionSettings from './RevisionSettings.svelte'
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

  <RevisionSettings settings={revision.settings} frozen={revision.frozen} />

  <CardSection title="Shape">
    {#if revision.shape}
      <NodeTree tree={toTree(revision.shape, openStationId)} />
    {:else}
      <SecondaryText>This Revision has no Stations.</SecondaryText>
    {/if}
  </CardSection>

  <CardSection title="Skills">
    {#if revision.skills.length}
      <InlineStack gap="small">
        {#each revision.skills as skill (skill)}
          <Badge variant="outline">{skill}</Badge>
        {/each}
      </InlineStack>
    {:else}
      <SecondaryText>This Revision has no Skills.</SecondaryText>
    {/if}
  </CardSection>

  <RevisionReferences secrets={revision.secrets} extensions={revision.extensions} />
</Card>
