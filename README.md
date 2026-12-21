# README

## Worker y libvips en Heroku

El worker ejecuta `bin/jobs` y necesita la gema `ruby-vips` y la biblioteca nativa libvips 8.13 o posterior. El `Dockerfile` ya incluye libvips. En Heroku, verifica el stack y la versión instalada después del despliegue:

```sh
heroku stack --app NOMBRE_APP
heroku run --app NOMBRE_APP -- bundle exec ruby -e 'require "vips"; puts Vips.version_string'
```

Los stacks Heroku-24 y Heroku-26 incluyen una versión compatible. Heroku-22 incluye libvips 8.12, que no cumple el requisito de seguridad de Active Storage; para ese stack se necesita actualizar el stack o proporcionar una versión compatible. Consulta los [paquetes de los stacks](https://devcenter.heroku.com/articles/stack-packages) antes de desplegar.

Tras desplegar, verifica que `worker` esté activo y revisa sus logs. No es necesario ejecutar migraciones para agregar la gema.

Solid Queue también requiere sus tablas en la base de datos. El comando de release ejecuta las migraciones, incluida la creación inicial de estas tablas. Antes de desplegar, respalda la base de datos y revisa las tareas recurrentes en `config/recurring.yml`: el worker puede ejecutarlas al iniciar.

This README would normally document whatever steps are necessary to get the
application up and running.

Things you may want to cover:

* Ruby version

* System dependencies

* Configuration

* Database creation

* Database initialization

* How to run the test suite

* Services (job queues, cache servers, search engines, etc.)

* Deployment instructions

* ...
