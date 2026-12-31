import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Image, Text, View } from '@nucss/nitro-ui'
import type { CameraDebugStats } from 'app-dartcamera'
import dart from '~/assets/dart.png'
import cup from '~/assets/cup.png'
import { Display, modeArt } from './Arcade'

export type AppRoute = 'play' | 'match' | 'leaderboard' | 'camera'

export interface TopNavBarProps {
  route: AppRoute
  onSelectRoute: (route: AppRoute) => void
  hasActiveMatch: boolean
  cameraStats: CameraDebugStats
  cameraPermission: string
  isCameraReady: boolean
}

export function TopNavBar({
  route,
  onSelectRoute,
  hasActiveMatch,
  cameraStats,
  cameraPermission,
  isCameraReady,
}: TopNavBarProps) {
  const cameraLabel = isCameraReady
    ? cameraStats.activeCameraIsExternal
      ? 'USB-C ready'
      : 'Ready'
    : cameraStats.isCalibrated
      ? cameraStats.detectorState === 'clear_board'
        ? 'Pull darts'
        : 'Finding board'
      : cameraPermission === 'authorized'
        ? cameraStats.activeCameraIsExternal
          ? 'Finding board'
          : 'Calibrate'
        : 'Manual'
  const tabs = [
    { id: 'play', label: 'New game', art: modeArt.x01 },
    { id: 'match', label: 'Live match', art: modeArt.count_up },
    { id: 'leaderboard', label: 'Leaderboard', art: cup },
  ] as const
  return (
    <View className="flex flex-row h-[68px] shrink-0 items-center justify-between px-6 border-b border-border">
      <View className="flex flex-row items-center gap-1">
        <Image image={dart} layout={{ width: 42, height: 42 }} />
        <View className="flex flex-row">
          <Display className="text-[30px]">NITRO</Display>
          <Display className="text-[30px] text-gold">DARTS</Display>
        </View>
      </View>
      <View className="flex flex-row gap-3 h-full">
        {tabs.map(({ id, label, art }) => {
          if (id === 'match' && !hasActiveMatch) return null
          const active = route === id
          return (
            <Pressable
              key={id}
              onPress={() => onSelectRoute(id)}
              className={cn(
                'flex flex-row items-center btn-press gap-2 px-3 border-b-[3px]',
                active ? 'border-gold' : 'border-transparent'
              )}
            >
              <Image image={art} layout={{ width: 27, height: 27 }} />
              <Text className={cn('text-base font-bold', active ? 'text-gold' : 'text-muted')}>
                {label}
              </Text>
            </Pressable>
          )
        })}
      </View>
      <Pressable
        onPress={() => onSelectRoute('camera')}
        className={cn(
          'flex flex-row btn-press items-center gap-2 px-3 h-11 rounded-xl',
          route === 'camera' ? 'bg-arena' : 'bg-surface'
        )}
      >
        <View className={cn('w-2.5 h-2.5 rounded-full', isCameraReady ? 'bg-success' : 'bg-warning')} />
        <Text className="text-sm font-bold text-foreground">Camera</Text>
        <Text className={cn('text-sm', route === 'camera' ? 'text-foreground' : 'text-muted')}>
          {cameraLabel}
        </Text>
      </Pressable>
    </View>
  )
}
