declare module 'electron' {
  export interface BrowserWindowOptions {
    width?: number;
    height?: number;
    minWidth?: number;
    minHeight?: number;
    useContentSize?: boolean;
    frame?: boolean;
    titleBarStyle?: string;
    show?: boolean;
    icon?: string;
    backgroundColor?: string;
    webPreferences?: {
      preload?: string;
      contextIsolation?: boolean;
      nodeIntegration?: boolean;
      sandbox?: boolean;
    };
  }

  export interface ContextMenuParams {
    selectionText?: string;
    isEditable?: boolean;
    editFlags?: {
      canCut?: boolean;
      canCopy?: boolean;
      canPaste?: boolean;
      canSelectAll?: boolean;
    };
  }

  export interface Rectangle {
    x: number;
    y: number;
    width: number;
    height: number;
  }

  export interface WebFrameMain {
    url: string;
    parent?: WebFrameMain | null;
    top?: WebFrameMain | null;
    processId?: number;
    routingId?: number;
  }

  export interface IpcMainInvokeEvent {
    sender: WebContents;
    senderFrame: WebFrameMain | null;
    processId?: number;
    frameId?: number;
  }

  export interface WillFrameNavigateDetails {
    preventDefault(): void;
    url: string;
    isMainFrame?: boolean;
    frame?: WebFrameMain | null;
  }

  export interface WebContents {
    send(channel: string, ...args: unknown[]): void;
    mainFrame?: WebFrameMain;
    session?: Session;
    toggleDevTools(): void;
    on(event: 'context-menu', listener: (event: unknown, params: ContextMenuParams) => void): void;
    on(
      event: 'will-navigate',
      listener: (event: { preventDefault(): void }, url: string) => void,
    ): void;
    on(
      event: 'will-frame-navigate',
      listener: (details: WillFrameNavigateDetails) => void,
    ): void;
    on(event: 'will-attach-webview', listener: (event: { preventDefault(): void }) => void): void;
    setWindowOpenHandler(handler: (details: { url: string }) => { action: 'allow' | 'deny' }): void;
  }

  export interface WebRequestDetails {
    url: string;
    resourceType?: string;
    responseHeaders?: Record<string, string[]>;
  }

  export interface WebRequest {
    onHeadersReceived(
      listener: (
        details: WebRequestDetails,
        callback: (response: { responseHeaders?: Record<string, string[]> }) => void,
      ) => void,
    ): void;
  }

  export interface Session {
    webRequest?: WebRequest;
    setPermissionCheckHandler(
      handler: (webContents: WebContents | null, permission: string) => boolean,
    ): void;
    setPermissionRequestHandler(
      handler: (
        webContents: WebContents | null,
        permission: string,
        callback: (granted: boolean) => void,
      ) => void,
    ): void;
  }

  export class BrowserWindow {
    constructor(options?: BrowserWindowOptions);
    webContents: WebContents;
    isDestroyed(): boolean;
    isMinimized(): boolean;
    isMaximized(): boolean;
    isVisible(): boolean;
    isAlwaysOnTop(): boolean;
    restore(): void;
    focus(): void;
    show(): void;
    hide(): void;
    minimize(): void;
    maximize(): void;
    unmaximize(): void;
    close(): void;
    destroy(): void;
    setAlwaysOnTop(flag: boolean): void;
    setBackgroundColor(color: string): void;
    getBounds(): Rectangle;
    setBounds(bounds: Rectangle): void;
    once(event: string, listener: () => void): this;
    on(event: string, listener: (event: { preventDefault(): void }) => void): this;
    loadFile(filePath: string): Promise<void>;
    loadURL(url: string): Promise<void>;
  }

  export interface MenuItemConstructorOptions {
    label?: string;
    role?: string;
    enabled?: boolean;
    visible?: boolean;
    type?: 'normal' | 'separator' | 'radio' | 'checkbox' | 'submenu';
    checked?: boolean;
    submenu?: MenuItemConstructorOptions[];
    click?: () => void;
  }

  export class Menu {
    static buildFromTemplate(template: MenuItemConstructorOptions[]): Menu;
    popup(options?: { window?: BrowserWindow }): void;
  }

  export class Tray {
    constructor(image: unknown);
    setToolTip(tip: string): void;
    setImage(image: unknown): void;
    setContextMenu(menu: Menu | null): void;
    popUpContextMenu(menu?: Menu): void;
    on(event: string, listener: () => void): this;
    destroy(): void;
  }

  export const screen: {
    getDisplayMatching(rect: Rectangle): { workArea: Rectangle };
  };

  export const webUtils: {
    getPathForFile(file: unknown): string;
  };

  export interface NativeImage {
    isEmpty(): boolean;
  }

  export const nativeImage: {
    createFromPath(path: string): NativeImage;
    createEmpty(): NativeImage;
  };

  export const nativeTheme: {
    shouldUseDarkColors: boolean;
    on(event: string, listener: () => void): void;
  };

  export const globalShortcut: {
    register(accelerator: string, callback: () => void): boolean;
    unregisterAll(): void;
  };

  export const app: {
    getVersion(): string;
    isPackaged: boolean;
    requestSingleInstanceLock(): boolean;
    quit(): void;
    relaunch(options?: { args?: string[]; execPath?: string }): void;
    exit(exitCode?: number): void;
    whenReady(): Promise<void>;
    setLoginItemSettings(settings: { openAtLogin: boolean }): void;
    setAsDefaultProtocolClient(protocol: string): boolean;
    commandLine: { hasSwitch(switchName: string): boolean };
    getPath(name: string): string;
    setPath(name: string, value: string): void;
    setAppUserModelId(id: string): void;
    on(event: string, listener: (...args: unknown[]) => void): void;
  };

  export const ipcMain: {
    handle(
      channel: string,
      listener: (event: IpcMainInvokeEvent, ...args: any[]) => unknown,
    ): void;
  };

  export const ipcRenderer: {
    invoke(channel: string, ...args: unknown[]): Promise<any>;
    on(channel: string, listener: (event: unknown, ...args: any[]) => void): void;
    removeListener(
      channel: string,
      listener: (event: unknown, ...args: any[]) => void,
    ): void;
  };

  export const contextBridge: {
    exposeInMainWorld(apiKey: string, api: unknown): void;
  };

  export const dialog: {
    showOpenDialog(
      window: BrowserWindow,
      options: {
        properties?: string[];
        filters?: Array<{ name: string; extensions: string[] }>;
      },
    ): Promise<{ canceled: boolean; filePaths: string[] }>;
    showSaveDialog(
      window: BrowserWindow,
      options: {
        defaultPath?: string;
        filters?: Array<{ name: string; extensions: string[] }>;
      },
    ): Promise<{ canceled: boolean; filePath?: string }>;
    showMessageBox(
      window: BrowserWindow | undefined,
      options: {
        type?: string;
        buttons?: string[];
        defaultId?: number;
        cancelId?: number;
        title?: string;
        message: string;
      },
    ): Promise<{ response: number }>;
    showMessageBox(options: {
      type?: string;
      buttons?: string[];
      defaultId?: number;
      cancelId?: number;
      title?: string;
      message: string;
    }): Promise<{ response: number }>;
  };

  export const shell: {
    openPath(path: string): Promise<string>;
    openExternal(url: string): Promise<void>;
    showItemInFolder(fullPath: string): void;
  };

  export const powerMonitor: {
    on(event: 'shutdown', listener: () => void): void;
  };
}
