import accessibility from "./accessibility.json";
import auth from "./auth.json";
import automation from "./automation.json";
import common from "./common.json";
import cycle from "./cycle.json";
import editor from "./editor.json";
import emptyState from "./empty-state.json";
import home from "./home.json";
import inbox from "./inbox.json";
import integration from "./integration.json";
import moduleNs from "./module.json";
import navigation from "./navigation.json";
import notification from "./notification.json";
import page from "./page.json";
import powerK from "./power-k.json";
import projectSettings from "./project-settings.json";
import project from "./project.json";
import settings from "./settings.json";
import stickies from "./stickies.json";
import template from "./template.json";
import tour from "./tour.json";
import update from "./update.json";
import wiki from "./wiki.json";
import workItemType from "./work-item-type.json";
import workItem from "./work-item.json";
import workflow from "./workflow.json";
import workspaceSettings from "./workspace-settings.json";
import workspace from "./workspace.json";
import type { TNamespace } from "../../constants/namespaces";

export const enResources: Record<TNamespace, Record<string, unknown>> = {
  accessibility,
  auth,
  automation,
  common,
  cycle,
  editor,
  "empty-state": emptyState,
  home,
  inbox,
  integration,
  module: moduleNs,
  navigation,
  notification,
  page,
  "power-k": powerK,
  project,
  "project-settings": projectSettings,
  settings,
  stickies,
  template,
  tour,
  update,
  wiki,
  "work-item": workItem,
  "work-item-type": workItemType,
  workflow,
  workspace,
  "workspace-settings": workspaceSettings,
};
