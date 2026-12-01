import { createRouter, createWebHistory } from "vue-router";
import CardsView from "./views/CardsView.vue";
import HomeView from "./views/HomeView.vue";

// The parent record has no component, so a view is rendered by App's own RouterView, and the
// route of a view matches two records.
export default createRouter({
  history: createWebHistory(),
  routes: [
    {
      path: "/",
      children: [
        { path: "", name: "home", component: HomeView },
        { path: "cards", name: "cards", component: CardsView },
      ],
    },
  ],
});
