import { Container, getContainer } from "@cloudflare/containers";

export interface Env {
  SAKE_CELLAR: DurableObjectNamespace<SakeCellarContainer>;
  SQLQL_READ_URL: string;
  SQLQL_WRITE_URL: string;
  SAKE_ADMIN_TOKEN: string;
  SAKE_ADMIN_ACTOR?: string;
  CF_ACCESS_TEAM_DOMAIN?: string;
  CF_ACCESS_AUD?: string;
  SAKE_ADMIN_EMAILS?: string;
  ALLOWED_ORIGINS?: string;
}

export class SakeCellarContainer extends Container<Env> {
  defaultPort = 8080;
  sleepAfter = "15m";

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.envVars = {
      RACK_ENV: "production",
      PORT: "8080",
      SQLQL_READ_URL: env.SQLQL_READ_URL,
      SQLQL_WRITE_URL: env.SQLQL_WRITE_URL,
      SAKE_ADMIN_TOKEN: env.SAKE_ADMIN_TOKEN,
      SAKE_ADMIN_ACTOR: env.SAKE_ADMIN_ACTOR ?? "yancya",
      CF_ACCESS_TEAM_DOMAIN: env.CF_ACCESS_TEAM_DOMAIN ?? "",
      CF_ACCESS_AUD: env.CF_ACCESS_AUD ?? "",
      SAKE_ADMIN_EMAILS: env.SAKE_ADMIN_EMAILS ?? "",
      ALLOWED_ORIGINS: env.ALLOWED_ORIGINS ?? "https://sake.yancya.club",
      SAKE_ENABLE_CDC: "true",
    };
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const container = getContainer(env.SAKE_CELLAR, "primary");
    return container.fetch(request);
  },
};
