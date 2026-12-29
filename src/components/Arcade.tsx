import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Image, Text, View } from '@nucss/nitro-ui'
import type { ImageLoader } from 'nitro-ui-renderer/hybrids'
import board from '~/assets/bullseye.png'
import target from '~/assets/target.png'
import cricket from '~/assets/cricket.png'
import bolt from '~/assets/bolt.png'
import clock from '~/assets/clock.png'
import star from '~/assets/shanghai.png'
import skull from '~/assets/killer.png'
import sun from '~/assets/sun.png'
import frog from '~/assets/frog.png'
import ghost from '~/assets/ghost.png'
import imp from '~/assets/imp.png'
import cat from '~/assets/cat.png'
import bot from '~/assets/bot.png'
import fox from '~/assets/fox.png'
import alien from '~/assets/alien.png'
import { PLAYER_AVATAR_COLORS } from '~/darts/playerStorage'
import type { GameMode } from '~/darts/types'

export const modeArt: Record<GameMode, ImageLoader> = {
  x01: target,
  cricket,
  count_up: bolt,
  around_the_clock: clock,
  shanghai: star,
  killer: skull,
}

// Keep the saved color as the identity so existing rosters get the same mascot everywhere.
const mascots = [sun, frog, ghost, imp, cat, bot, fox, alien]

export function Mascot({ color, size }: { color: string; size: number }) {
  const index = PLAYER_AVATAR_COLORS.findIndex((hex) => hex === color?.toUpperCase())
  return (
    <Image
      image={mascots[index] ?? sun}
      className="shrink-0"
      resizeMode="contain"
      layout={{ width: size, height: size }}
    />
  )
}

export function Display({ children, className }: { children: string; className?: string }) {
  return (
    <Text numberOfLines={1} className={cn('display-type', className)}>
      {children}
    </Text>
  )
}

export function Launch({
  label,
  onPress,
  disabled,
}: {
  label: string
  onPress: () => void
  disabled?: boolean
}) {
  return (
    <Pressable
      disabled={disabled}
      onPress={onPress}
      className="launch btn-press flex flex-row items-center justify-center gap-3 rounded-2xl h-16"
    >
      <Display className="text-[26px] text-background">{label}</Display>
      <Text className="text-background text-2xl font-bold">→</Text>
    </Pressable>
  )
}

export function Hero({ title, subtitle }: { title: string; subtitle: string }) {
  return (
    <View className="hero relative overflow-hidden flex flex-col justify-center h-[156px] shrink-0 rounded-3xl bg-arena px-6">
      <Image image={board} className="hero-art absolute right-0 top-0 h-full" resizeMode="contain" />
      <Display className="text-[48px]">{title}</Display>
      <Text className="text-foreground font-semibold text-base">{subtitle}</Text>
    </View>
  )
}
