import { vpnExtension, VpnExtensionAbility, connection } from '@kit.NetworkKit'
import { Want } from '@kit.AbilityKit'
import { rpc } from '@kit.IPCKit'
import { adoptConcordTunFd, setConcordPlatformHost } from 'core'
import { AccessControlMode, VpnOptions } from '../models/State'
import { ChunkedSender, ChunkedReader } from '../utils/Rpc'
import ConcordSession from '../utils/ConcordSession'
import AbilityConstant from '@ohos.app.ability.AbilityConstant'
import NetworkManager from '../managers/NetworkManager'

const IPV4_ADDRESS = '172.19.0.1/30'
const IPV6_ADDRESS = 'fdfe:dcba:9876::1/126'
const DNS = '172.19.0.2'
const DNS6 = 'fdfe:dcba:9876::2'
const NET_ANY = '0.0.0.0'
const NET_ANY6 = '::'
const VPN_MTU = 9000

interface CoreInit {
  home: string
  sdkInt: number
}

interface WholeProfile {
  path: string
  selection: Record<string, string>
  options: ProfileOptions
}

interface ProfileOptions {
  testUrl: string
}

interface ProfileSource {
  whole: WholeProfile
}

interface ApplyParams {
  source: ProfileSource
}

interface InheritedTun {
  kind: string
  handle: number
}

interface StartTun {
  source: InheritedTun
  mtu: number
  address: string[]
  dns: string[]
}

interface NetworkUpdate {
  dnsServers: string[]
}

export enum RPCType {
  invokeMethod,
  quickSetup,
  updateNotificationParams,
  startService,
  stopService,
  setEventListener,
  setCrashlytics,
  getRunTime,
}

export class ServiceStub extends rpc.RemoteObject {
  private parent: VpnExtAbility
  private reader: ChunkedReader = new ChunkedReader()

  constructor(descriptor: string, parent: VpnExtAbility) {
    super(descriptor)
    this.parent = parent
  }

  onRemoteMessageRequest(code: number, send: rpc.MessageSequence, reply: rpc.MessageSequence, option: rpc.MessageOption): boolean | Promise<boolean> {
    if (code === RPCType.setEventListener) {
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleSetEventListener(remote)
      return true
    } else if (code === RPCType.invokeMethod) {
      const data = this.reader.read(send)
      if (data === null) return true
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleInvokeMethod(data, remote)
      return true
    } else if (code === RPCType.startService) {
      const raw = this.reader.read(send)
      if (raw === null) return true
      const vpnOptions = JSON.parse(raw) as VpnOptions
      const runTime = send.readLong()
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleStartService(vpnOptions, runTime, remote)
      return true
    } else if (code === RPCType.stopService) {
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleStopService(remote)
      return true
    } else if (code === RPCType.getRunTime) {
      this.parent.handleGetRunTime(reply)
      return true
    } else if (code === RPCType.quickSetup) {
      const setupParams = this.reader.read(send)
      if (setupParams === null) return true
      const initParams = send.readString()
      const remote = send.readRemoteObject() as rpc.RemoteObject
      this.parent.handleQuickSetup(initParams, setupParams, remote)
      return true
    } else if (code === RPCType.updateNotificationParams) {
      return true
    } else if (code === RPCType.setCrashlytics) {
      return true
    } else {
      return false
    }
  }
}

export default class VpnExtAbility extends VpnExtensionAbility {
  private service: ServiceStub | undefined
  private vpnConnection: vpnExtension.VpnConnection | undefined
  private vpnId: string | undefined
  private networkManager: NetworkManager | undefined
  private runTime: number = 0
  private sender: ChunkedSender = new ChunkedSender()
  private control: ConcordSession = new ConcordSession()
  private app: ConcordSession = new ConcordSession()
  private transition: Promise<void> = Promise.resolve()

  onCreate(want: Want): void {
    this.vpnConnection = vpnExtension.createVpnConnection(this.context)
    this.networkManager = new NetworkManager()
    setConcordPlatformHost(null)
  }

  onDestroy(): void {
    this.app.close()
    this.schedule(() => this.stopService()).finally(() => {
      this.control.close()
      setConcordPlatformHost()
    })
  }

  onConnect(want: Want): rpc.RemoteObject {
    if (!this.service) this.service = new ServiceStub('ServiceStub', this)
    return this.service
  }

  onDisconnect(want: Want): void {
    this.app.close()
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    if (level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL) {
      this.control.call('core.releaseMemory').catch((error: Error) => console.error(error.message))
    }
  }

  private toLinkAddress(cidr: string, family: number): vpnExtension.LinkAddress {
    const parts = cidr.split('/')
    const address: connection.NetAddress = { address: parts[0], family }
    return { address, prefixLength: Number(parts[1]) }
  }

  private toRouteInfo(cidr: string, family: number): vpnExtension.RouteInfo {
    const destination = this.toLinkAddress(cidr, family)
    const gateway: connection.NetAddress = { address: '', family }
    return {
      interface: 'vpn-tun',
      destination,
      gateway,
      hasGateway: false,
      isDefaultRoute: destination.prefixLength === 0,
    }
  }

  private toVpnConfig(options: VpnOptions, vpnId?: string): vpnExtension.VpnConfig {
    const ipv4RouteAddress = options.routeAddress.filter((it) => !it.includes(':'))
    const ipv6RouteAddress = options.routeAddress.filter((it) => it.includes(':'))

    const addresses: vpnExtension.LinkAddress[] = [this.toLinkAddress(IPV4_ADDRESS, 1)]
    const routes: vpnExtension.RouteInfo[] = ipv4RouteAddress.length > 0
      ? ipv4RouteAddress.map((it) => this.toRouteInfo(it, 1))
      : [this.toRouteInfo(`${NET_ANY}/0`, 1)]
    const dnsAddresses: string[] = [DNS]

    if (options.ipv6) {
      addresses.push(this.toLinkAddress(IPV6_ADDRESS, 2))
      routes.push(...(ipv6RouteAddress.length > 0
        ? ipv6RouteAddress.map((it) => this.toRouteInfo(it, 2))
        : [this.toRouteInfo(`${NET_ANY6}/0`, 2)]))
      dnsAddresses.push(DNS6)
    }

    const config: vpnExtension.VpnConfig = {
      addresses,
      routes,
      dnsAddresses,
      mtu: VPN_MTU,
      isIPv4Accepted: true,
      isIPv6Accepted: options.ipv6,
      isBlocking: !options.allowBypass,
    }
    if (vpnId) config.vpnId = vpnId

    const accessControl = options.accessControlProps
    if (accessControl.enable) {
      if (accessControl.mode === AccessControlMode.ACCEPT_SELECTED) {
        config.trustedApplications = [...accessControl.acceptList, this.context.applicationInfo.name]
      } else {
        config.blockedApplications = accessControl.rejectList.filter((it) => it !== this.context.applicationInfo.name)
      }
    }

    return config
  }

  private toTunAddress(options: VpnOptions): string[] {
    return options.ipv6 ? [IPV4_ADDRESS, IPV6_ADDRESS] : [IPV4_ADDRESS]
  }

  private toTunDns(options: VpnOptions): string[] {
    if (options.dnsHijacking) {
      return options.ipv6 ? [NET_ANY, NET_ANY6] : [NET_ANY]
    }
    return options.ipv6 ? [DNS, DNS6] : [DNS]
  }

  private protect(socketFd: number): Promise<void> {
    return this.vpnConnection?.protect(socketFd).catch((err: Error) => {
      console.log(`Call protect failed <= ${err.message ?? err}`)
      return Promise.reject()
    }) ?? Promise.reject()
  }

  private sendCallback(remote: rpc.RemoteObject, data: string): void {
    this.sender.send(remote, 0, data, null)
  }

  private sendResult(remote: rpc.RemoteObject, runTime: number): void {
    const options = new rpc.MessageOption()
    const send = rpc.MessageSequence.create()
    const reply = rpc.MessageSequence.create()
    options.setAsync(false)
    send.writeLong(runTime)
    remote.sendMessageRequest(0, send, reply, options).finally(() => {
      send.reclaim()
      reply.reclaim()
    })
  }

  handleSetEventListener(remote: rpc.RemoteObject): void {
    this.app.onEvent = (frame: string) => this.sendCallback(remote, frame)
  }

  handleInvokeMethod(data: string, remote: rpc.RemoteObject): void {
    this.app.forward(data, (frame: string) => this.sendCallback(remote, frame))
  }

  handleStartService(vpnOptions: VpnOptions, runTime: number, remote: rpc.RemoteObject): void {
    this.schedule(async () => {
      try {
        await this.startService(vpnOptions, runTime)
      } catch (error) {
        console.error((error as Error).message)
        await this.stopService()
      }
    }).finally(() => this.sendResult(remote, this.runTime))
  }

  private schedule(change: () => Promise<void>): Promise<void> {
    const next = this.transition.then(change)
    this.transition = next.catch((error: Error) => console.error(error.message))
    return next
  }

  private async startService(options: VpnOptions, runTime: number): Promise<void> {
    if (options.enable && !this.vpnId) {
      const connection = this.vpnConnection
      if (!connection || !setConcordPlatformHost((fd: number) => this.protect(fd))) {
        throw new Error('Concord could not register the VPN host')
      }
      const vpnId = await connection.generateVpnId()
      const fd = await connection.create(this.toVpnConfig(options))
      this.vpnId = vpnId
      const handle = adoptConcordTunFd(fd)
      if (handle === 0) throw new Error('Concord could not adopt the TUN descriptor')
      const tun: StartTun = {
        source: { kind: 'inherited', handle },
        mtu: VPN_MTU,
        address: this.toTunAddress(options),
        dns: this.toTunDns(options),
      }
      await this.control.call('tun.start', tun)
    }
    await this.control.call('engine.start')
    if (this.runTime === 0) {
      await this.networkManager?.subscribe((addresses: string) => {
        const update: NetworkUpdate = { dnsServers: addresses.split(',').filter((address: string) => !!address) }
        this.control.call('network.update', update).catch((error: Error) => console.error(error.message))
      })
    }
    this.runTime = runTime !== 0 ? runTime : Date.now()
  }

  private async stopService(): Promise<void> {
    if (this.vpnId) {
      await this.control.call('tun.stop').catch((error: Error) => console.error(error.message))
      await this.vpnConnection?.destroy().catch((error: Error) => console.error(error.message))
      this.vpnId = undefined
    }
    setConcordPlatformHost(null)
    await this.control.call('engine.stop').catch((error: Error) => console.error(error.message))
    await this.networkManager?.unsubscribe().catch((error: Error) => console.error(error.message))
    this.runTime = 0
  }

  handleStopService(remote: rpc.RemoteObject): void {
    this.schedule(() => this.stopService()).finally(() => this.sendResult(remote, this.runTime))
  }

  handleGetRunTime(reply: rpc.MessageSequence): void {
    reply.writeLong(this.runTime)
  }

  handleQuickSetup(initParams: string, setupParams: string, remote: rpc.RemoteObject): void {
    const init = JSON.parse(initParams) as Record<string, string | number>
    const setup = JSON.parse(setupParams) as Record<string, string | Record<string, string>> | null
    const config: CoreInit = { home: init['home-dir'] as string, sdkInt: init['version'] as number }
    const selection = setup === null ? undefined : setup['selected-map'] as Record<string, string> | undefined
    const testUrl = setup === null ? undefined : setup['test-url'] as string | undefined
    const apply: ApplyParams = {
      source: { whole: {
        path: `${config.home}/config.yaml`,
        selection: selection ?? {},
        options: { testUrl: testUrl ?? '' },
      } },
    }
    this.schedule(async () => {
      await this.control.call('core.init', config)
      await this.control.call('config.apply', apply)
      this.sendCallback(remote, '')
    }).catch((error: Error) => this.sendCallback(remote, error.message))
  }
}

