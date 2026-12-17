# syntax=docker/dockerfile:1
# Image de production : build Vite, puis nginx sert les fichiers statiques et relaie les
# appels d'API (/auth, /catalogue, /order, /delivery, /reporting) à Kong (nginx.conf).
# Mêmes appels relatifs qu'en développement avec le proxy Vite : pas de CORS.

# Build sur glibc (slim) : sur Alpine (musl), le parseur natif de Rollup manque de pile pour
# le bundle du back-office (« Code is nested too deeply »).
FROM node:22-slim AS build
WORKDIR /app
# Pas de hooks git (husky) dans l'image
ENV HUSKY=0
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
# Variables Vite lues au build (front-web : clé publique Stripe, publique par nature)
ARG VITE_STRIPE_PUBLISHABLE_KEY=
ENV VITE_STRIPE_PUBLISHABLE_KEY=$VITE_STRIPE_PUBLISHABLE_KEY
RUN npm run build

FROM nginx:1.29-alpine AS production
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
EXPOSE 80
