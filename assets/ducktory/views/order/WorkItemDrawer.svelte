<script lang="ts" module>
  import type { Moment, SanitizedHtml } from '../../design-system'
  import type { OrderState } from '../shared/StateBadge.svelte'
  import type { AttachmentProps } from './Attachments.svelte'

  export interface WorkItemProps {
    id: string
    title: string
    state: OrderState
    station: string | null
    blocker: { since: Moment | null; reason: string; detail: string | null } | null
    worker: 'waiting' | 'assigned' | 'working' | null
    took: string
    worked: string
    turns: number
    waitedToStart: string
    waitedForWorkbench: string | null
    waitedForReview: string
    spent: string
    budget: string
    outOfBudget: boolean
    requestSanitizedHtml: SanitizedHtml | null
    resultSanitizedHtml: SanitizedHtml | null
    attachments: AttachmentProps[]
    returnedAttachments: AttachmentProps[]
    happenings: { id: number; heading: string; at: Moment; sanitizedHtml: SanitizedHtml | null }[]
  }
</script>

<script lang="ts">
  import {
    Alert,
    BlockStack,
    Drawer,
    DrawerContent,
    DrawerDescription,
    DrawerTitle,
    Expandable,
    Fact,
    Facts,
    Prose,
    SecondaryText,
    SectionHeading,
    Separator,
    Timestamp,
  } from '../../design-system'
  import StateBadge from '../shared/StateBadge.svelte'
  import Attachments from './Attachments.svelte'

  const workerStates = { waiting: 'Waiting for one', assigned: 'Assigned', working: 'Working' }

  let { item, onClose }: { item: WorkItemProps | null; onClose: () => void } = $props()

  let kept = $state.raw<WorkItemProps | null>(null)
  $effect(() => {
    if (item) kept = item
  })
  const shown = $derived(item ?? kept)
</script>

{#snippet text(label: string, sanitizedHtml: SanitizedHtml | null, missing: string, more: string)}
  <BlockStack element="section" gap="small">
    <SectionHeading variant="minor">{label}</SectionHeading>
    {#if sanitizedHtml}
      <Expandable moreLabel={more}><Prose {sanitizedHtml} /></Expandable>
    {:else}
      <SecondaryText>{missing}</SecondaryText>
    {/if}
  </BlockStack>
{/snippet}

<Drawer modal={false} closeOnOutsidePress open={item !== null} onOpenChange={(open) => { if (!open) onClose() }}>
  <DrawerContent>
    {#if shown}
      {#key shown.id}
        <BlockStack gap="large" class="scroll-mt-6" {@attach (node) => node.scrollIntoView({ block: 'start' })}>
          <BlockStack gap="small" align="start">
            <StateBadge state={shown.state} />
            <DrawerTitle>{shown.title}</DrawerTitle>
            {#if shown.station}<DrawerDescription>{shown.station}</DrawerDescription>{/if}
          </BlockStack>

          {#if shown.blocker}
            <Alert tone="warning" title="Blocked">
              {#if shown.blocker.since}<p>Raised: <Timestamp {...shown.blocker.since} /></p>{/if}
              <p>Reason: {shown.blocker.reason}.</p>
              {#if shown.blocker.detail}<p>{shown.blocker.detail}</p>{/if}
              <p>A member or the Station above it can retry it, which clears the Blocker.</p>
            </Alert>
          {/if}

          <Facts>
            {#if shown.worker}<Fact label="Worker" value={workerStates[shown.worker]} />{/if}
            <Fact label="Took" value={shown.took} />
            <Fact label="Worker worked" value={shown.worked} note={shown.turns ? `${shown.turns} ${shown.turns === 1 ? 'Turn' : 'Turns'}` : undefined} />
            <Fact label="Waited to start" value={shown.waitedToStart} />
            {#if shown.waitedForWorkbench}<Fact label="Waited for a Workbench" value={shown.waitedForWorkbench} />{/if}
            <Fact label="Waited for review" value={shown.waitedForReview} />
            <Fact label="Spent" value="{shown.spent} of {shown.budget}" note={shown.outOfBudget ? 'Paused, out of budget' : undefined} flagged={shown.outOfBudget} />
          </Facts>

          {@render text('Request', shown.requestSanitizedHtml, 'No request was written.', 'Show the full request')}
          {@render text('Result', shown.resultSanitizedHtml, 'No result yet.', 'Show the full result')}
          <Attachments label="Attachments" attachments={shown.attachments} />
          <Attachments label="Returned attachments" attachments={shown.returnedAttachments} />

          {#if shown.happenings.length}
            <BlockStack element="section" gap="medium">
              <SectionHeading variant="minor">Along the way</SectionHeading>
              {#each shown.happenings as happening (happening.id)}
                <Separator />
                <BlockStack gap="tight">
                  <p>{happening.heading}</p>
                  <SecondaryText><Timestamp {...happening.at} /></SecondaryText>
                  {#if happening.sanitizedHtml}<Prose sanitizedHtml={happening.sanitizedHtml} />{/if}
                </BlockStack>
              {/each}
            </BlockStack>
          {/if}
        </BlockStack>
      {/key}
    {/if}
  </DrawerContent>
</Drawer>
