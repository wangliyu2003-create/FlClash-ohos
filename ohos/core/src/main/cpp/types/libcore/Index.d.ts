export const openConcordSession: (receiver: (frame: string) => void) => number;
export const sendConcordFrame: (session: number, frame: string) => boolean;
export const closeConcordSession: (session: number) => void;
export const adoptConcordTunFd: (fd: number) => number;
export const setConcordPlatformHost: (protect?: ((fd: number) => Promise<void>) | null) => boolean;
