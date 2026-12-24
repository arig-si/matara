<script lang="ts" module>
  export interface Station {
    id: string
    name: string
    title: string | null
    job: string | null
    root: boolean
    group: string
    skills: string[]
  }
</script>

<script lang="ts">
  import { untrack } from 'svelte'
  import { Badge, BlockStack, CardSection, Drawer, DrawerContent, DrawerTitle, InlineStack, SecondaryText } from '../../design-system'

  let { station, onClose }: { station: Station | null; onClose: () => void } = $props()

  let shown = $state(untrack(() => station))

  $effect.pre(() => {
    if (station) shown = station
  })
</script>

<Drawer modal={false} closeOnOutsidePress open={station !== null} onOpenChange={(open) => !open && onClose()}>
  <DrawerContent>
    {#if shown}
      <BlockStack gap="large" class="wrap-anywhere">
        <BlockStack gap="tight" align="start">
          <InlineStack gap="small" class="pr-10">
            <DrawerTitle aria-live="polite" class="pr-0">{shown.title ?? shown.name}</DrawerTitle>
            {#if shown.root}<Badge variant="outline">Root of its group</Badge>{/if}
          </InlineStack>
          {#if shown.title}<SecondaryText>{shown.name}</SecondaryText>{/if}
        </BlockStack>

        <CardSection title="Group" text={shown.group} />

        <CardSection title="Job" text={shown.job ?? undefined}>
          {#if !shown.job}<SecondaryText>No job</SecondaryText>{/if}
        </CardSection>

        <CardSection title="Skills">
          {#if shown.skills.length}
            <InlineStack gap="small">
              {#each shown.skills as skill (skill)}
                <Badge variant="outline">{skill}</Badge>
              {/each}
            </InlineStack>
          {:else}
            <SecondaryText>No Skills</SecondaryText>
          {/if}
        </CardSection>
      </BlockStack>
    {/if}
  </DrawerContent>
</Drawer>
