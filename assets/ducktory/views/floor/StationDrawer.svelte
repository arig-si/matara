<script lang="ts" module>
  export interface Station {
    id: string
    name: string
    title: string | null
    job: string | null
    root: boolean
    group: string
    profiles: { name: string; harness: string; model: string }[]
    skills: string[]
  }
</script>

<script lang="ts">
  import { untrack } from 'svelte'
  import { Badge, BlockStack, Card, CardSection, Drawer, DrawerContent, DrawerTitle, Fact, Facts, InlineStack, SecondaryText } from '../../design-system'

  let { station, onClose }: { station: Station | null; onClose: () => void } = $props()

  let shown = $state(untrack(() => station))

  $effect.pre(() => {
    if (station) shown = station
  })

  const openChanged = (open: boolean, details: { reason: string; event?: Event; cancel: () => void }) => {
    if (open) return
    if (details.reason === 'outside-press' && (details.event?.target as Element | null)?.closest('[data-slot="tree-node"]')) {
      details.cancel()
      return
    }
    onClose()
  }

  const escapeFromPage = (event: KeyboardEvent) => {
    if (station && event.key === 'Escape' && !event.defaultPrevented) onClose()
  }
</script>

<svelte:window onkeydown={escapeFromPage} />

<Drawer modal={false} closeOnOutsidePress open={station !== null} onOpenChange={openChanged}>
  <DrawerContent>
    {#if shown}
      <BlockStack gap="large" class="wrap-anywhere">
        <BlockStack gap="tight" align="start">
          <DrawerTitle>{shown.title ?? shown.name}</DrawerTitle>
          {#if shown.title}<SecondaryText>{shown.name}</SecondaryText>{/if}
          {#if shown.root}<Badge variant="outline">Root of its group</Badge>{/if}
        </BlockStack>

        <CardSection title="Group"><p>{shown.group}</p></CardSection>

        {#if shown.job}
          <CardSection title="Job"><p class="whitespace-pre-line">{shown.job}</p></CardSection>
        {/if}

        {#if shown.profiles.length}
          <CardSection title="Profiles">
            {#each shown.profiles as profile (profile.name)}
              <Card title={profile.name}>
                <Facts>
                  <Fact label="Harness" value={profile.harness} />
                  <Fact label="Model" value={profile.model} />
                </Facts>
              </Card>
            {/each}
          </CardSection>
        {/if}

        {#if shown.skills.length}
          <CardSection title="Skills">
            <InlineStack gap="small">
              {#each shown.skills as skill (skill)}
                <Badge variant="outline">{skill}</Badge>
              {/each}
            </InlineStack>
          </CardSection>
        {/if}
      </BlockStack>
    {/if}
  </DrawerContent>
</Drawer>
