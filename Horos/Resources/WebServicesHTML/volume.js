// Optional, same-origin CT viewer. All positions and rotations are in patient
// millimetres. The sole voxel store is a transient, linearly filtered RG8 texture.
(() => {
    'use strict';
    const element = id => document.getElementById(id);
    const xid = new URL(location.href).searchParams.get('xid');
    const open = element('open-ct'), close = element('close-ct'), status = element('ct-status');
    if (!open || !xid || !window.AbortController) return;
    const panel = element('ct-panel'), view = element('ct-view');
    const unsupported = 'This device cannot display this volume. The 2D viewer is available below.';
    const invalid = '3D needs one complete, regularly spaced CT phase within the size limit. The 2D viewer is available below.';
    const denied = '3D access ended. Check your login and access to the study.';
    const vertex = `#version 300 es
        out vec2 uv;
        void main() {
            vec2 p = vec2(gl_VertexID == 1 ? 3. : -1., gl_VertexID == 2 ? 3. : -1.);
            gl_Position = vec4(p, 0., 1.);
            uv = .5 * p;
        }`;
    const fragment = `#version 300 es
        precision highp float;
        precision highp sampler3D;
        in vec2 uv;
        out vec4 pixel;
        uniform sampler3D ct;
        uniform vec3 span, cursor, rightAxis, upAxis;
        uniform mat3 axes;
        uniform float field, crop, sampleStep;
        uniform int preset;
        uniform bool volume;
        vec3 project(vec3 mm) { return transpose(axes) * mm / span; }
        bool inside(vec3 p) { return all(lessThanEqual(abs(p), vec3(.5))); }
        float hu(vec3 p) {
            return dot(texture(ct, p + .5).rg, vec2(255., 65280.)) - 32768.;
        }
        void main() {
            vec3 offset = field * (rightAxis * uv.x + upAxis * uv.y);
            pixel = vec4(0., 0., 0., 1.);
            if (!volume) {
                vec3 p = project(offset + cursor);
                if (inside(p)) pixel.rgb = vec3(clamp((hu(p) + 760.) / 1800., 0., 1.));
                vec2 d = abs(uv);
                if (min(d.x,d.y) < fwidth(uv.x) && max(d.x,d.y) > .013)
                    pixel.rgb = mix(pixel.rgb, vec3(.1,.9,.9), .66);
                return;
            }
            vec3 ray = project(-cross(rightAxis, upAxis));
            vec3 base = project(offset);
            float depth = dot(abs(transpose(axes) * cross(rightAxis, upAxis)), span);
            float start = (crop - .5) * depth;
            float stepMM = max(sampleStep, depth / 384.);
            float opacity = 0.;
            for (int i = 0; i < 384; ++i) {
                float distanceMM = start + (float(i) + .5) * stepMM;
                if (distanceMM > .5 * depth || opacity > .99) break;
                vec3 p = base + distanceMM * ray;
                if (!inside(p)) continue;
                float v = hu(p);
                float density = smoothstep(220., 780., v) * .45;
                vec3 color = mix(vec3(.54,.38,.23), vec3(1.,.99,.91), smoothstep(200.,1200.,v));
                if (preset == 1) {
                    density = smoothstep(-130.,120.,v) * .075;
                    color = mix(vec3(.57,.16,.09), vec3(1.,.87,.7), smoothstep(-50.,260.,v));
                } else if (preset == 2) {
                    density = smoothstep(-990.,-490.,v) * (1. - smoothstep(-470.,-150.,v)) * .09;
                    color = vec3(.57,.83,1.);
                }
                float a = (1. - opacity) * (1. - exp(-density * stepMM));
                pixel.rgb += a * color;
                opacity += a;
            }
        }`;

    function renderer(canvas, size) {
        const gl = canvas.getContext('webgl2', {alpha:false, antialias:false, depth:false});
        if (!gl || size.some(n => n > gl.getParameter(gl.MAX_3D_TEXTURE_SIZE))) throw unsupported;
        const program = gl.createProgram();
        for (const [kind, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
            const shader = gl.createShader(kind);
            gl.shaderSource(shader, source);
            gl.compileShader(shader);
            gl.attachShader(program, shader);
            gl.deleteShader(shader);
        }
        gl.linkProgram(program);
        if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw unsupported;
        gl.useProgram(program);
        const target = gl.TEXTURE_3D;
        const tex = gl.createTexture();
        gl.bindTexture(target, tex);
        gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
        gl.texStorage3D(target, 1, gl.RG8, ...size);
        for (const key of [gl.TEXTURE_WRAP_S, gl.TEXTURE_WRAP_T, gl.TEXTURE_WRAP_R])
            gl.texParameteri(target, key, gl.CLAMP_TO_EDGE);
        for (const key of [gl.TEXTURE_MIN_FILTER, gl.TEXTURE_MAG_FILTER])
            gl.texParameteri(target, key, gl.LINEAR);
        if (gl.getError() !== gl.NO_ERROR) throw unsupported;
        const uniform = name => gl.getUniformLocation(program, name);
        return {
            write(index, bytes) {
                gl.texSubImage3D(target, 0, 0, 0, index, size[0], size[1], 1, gl.RG, gl.UNSIGNED_BYTE, bytes);
                if (gl.getError() !== gl.NO_ERROR) throw unsupported;
            },
            draw(grid, span, field, cursor, planes) {
                gl.uniformMatrix3fv(uniform('axes'), false, grid.axes.flat());
                gl.uniform3fv(uniform('span'), span);
                gl.uniform3fv(uniform('cursor'), cursor);
                gl.uniform1f(uniform('field'), field);
                gl.uniform1f(uniform('sampleStep'), Math.min(...grid.spacing) * .75);
                gl.uniform1i(uniform('preset'), element('ct-preset').selectedIndex);
                gl.uniform1f(uniform('crop'), element('ct-cut').valueAsNumber / 100);
                const half = canvas.width / 2;
                planes.forEach(([right,up], i) => {
                    gl.viewport((i % 2) * half, i < 2 ? half : 0, half, half);
                    gl.uniform3fv(uniform('rightAxis'), right);
                    gl.uniform3fv(uniform('upAxis'), up);
                    gl.uniform1i(uniform('volume'), i === 3 ? 1 : 0);
                    gl.drawArrays(gl.TRIANGLES, 0, 3);
                });
            },
            destroy() {
                gl.deleteTexture(tex);
                gl.deleteProgram(program);
            }
        };
    }

    const offset = (p, axis, mm) => p.map((v,i) => v + mm * axis[i]);
    const dot = (a,b) => a.reduce((sum,v,i) => sum + v * b[i], 0);
    const rotate = (x,y,angle) => offset(x.map(v => v * Math.cos(angle)), y, Math.sin(angle));
    const angle = id => element(id).valueAsNumber * Math.PI / 180;
    function planes() {
        const x = [1,0,0], y = [0,1,0], z = [0,0,1];
        const u = rotate(x, y, angle('ct-angle')), v = rotate(y, x, -angle('ct-angle'));
        const down = rotate(v, z, angle('ct-tilt')), up = rotate(z, v, -angle('ct-tilt'));
        return [[u,down.map(a => -a),up], [u,up,down], [down,up,u], [rotate(x,y,angle('ct-orbit')),z]];
    }
    function interact(canvas, grid, gpu, signal, check) {
        const span = grid.size.map((n,i) => n * grid.spacing[i]);
        const field = Math.hypot(...span);
        const centre = grid.axes.reduce((p,a,i) => offset(p,a,(span[i]-grid.spacing[i])/2),grid.origin);
        let cursor, redraw;
        function paint() {
            redraw = null;
            if (signal.aborted) return;
            gpu.draw(grid, span, field, cursor, planes());
            status.textContent = 'LPS ' + offset(centre,cursor,1).map(v => v.toFixed(2)).join(', ') + ' mm';
        }
        function update() {
            check();
            if (!redraw) redraw = requestAnimationFrame(paint);
        }
        function reset() {
            for (const el of panel.querySelectorAll('input')) el.value = el.defaultValue;
            element('ct-preset').selectedIndex = 0;
            cursor = [0,0,0];
            update();
        }
        function move(event) {
            const rect = canvas.getBoundingClientRect();
            const rx = (event.clientX-rect.left)*2/rect.width, ry = (event.clientY-rect.top)*2/rect.height;
            const quadrant = Math.floor(rx) + 2 * Math.floor(ry);
            if (quadrant < 0 || quadrant >= 3) return;
            const [right, up, normal] = planes()[quadrant];
            let next;
            if (event.type === 'wheel') {
                event.preventDefault();
                next = offset(cursor, normal, Math.sign(event.deltaY)*Math.min(...grid.spacing));
            } else {
                next = offset(offset(cursor,right,(rx%1-.5)*field),up,(.5-ry%1)*field);
            }
            if (grid.axes.every((a,i) => Math.abs(dot(a,next)) <= (span[i]-grid.spacing[i])/2 + 1e-6)) {
                cursor = next;
                update();
            }
        }
        canvas.addEventListener('click',move,{signal});
        canvas.addEventListener('wheel',move,{signal,passive:false});
        panel.addEventListener('input',update,{signal});
        element('ct-reset').addEventListener('click',reset,{signal});
        signal.addEventListener('abort',() => cancelAnimationFrame(redraw),{once:true});
        reset();
    }
    async function start() {
        const controller = new AbortController(), signal = controller.signal;
        const canvas = document.createElement('canvas');
        canvas.width = canvas.height = 2 * Math.min(512, Math.max(256, Math.round(innerWidth / 2)));
        let gpu, expiry, lastAccess, checking = false;
        function stop(message) {
            if (signal.aborted) return;
            controller.abort();
            clearTimeout(expiry);
            if (gpu) gpu.destroy();
            const gl = canvas.getContext('webgl2');
            if (gl) gl.getExtension('WEBGL_lose_context')?.loseContext();
            canvas.remove();
            panel.hidden = close.hidden = true;
            open.hidden = false;
            status.textContent = message;
        }
        const cancel = () => stop('');
        open.hidden = true;
        close.hidden = false;
        close.textContent = 'Cancel';
        status.textContent = 'Checking CT geometry…';
        close.addEventListener('click',cancel,{signal});
        window.addEventListener('pagehide',cancel,{signal});
        document.addEventListener('visibilitychange',() => { if (document.hidden) cancel(); },{signal});
        document.addEventListener('submit',cancel,{signal});
        canvas.addEventListener('webglcontextlost',() => stop(unsupported),{signal});
        async function request(kind, type, frame) {
            const url = new URL('/series',location.origin);
            url.searchParams.set('xid',xid);
            url.searchParams.set('volume',kind);
            if (frame) url.searchParams.set('frame',frame);
            const result = await fetch(url,{signal, credentials:'same-origin', mode:'same-origin',
                cache:'no-store', redirect:'error', referrerPolicy:'no-referrer'});
            if (result.status === 422) throw invalid;
            if (!result.ok || result.headers.get('Content-Type')?.split(';')[0] !== type) throw denied;
            return result;
        }
        try {
            const grid = await (await request('grid','application/json')).json();
            const vector = v => Array.isArray(v) && v.length === 3 && v.every(Number.isFinite);
            if (!vector(grid.size) || grid.size.some(n => !Number.isInteger(n) || n < 2 || n > 2048)
                || !vector(grid.spacing) || grid.spacing.some(n => n <= 0) || !vector(grid.origin)
                || grid.axes.length !== 3 || !grid.axes.every(vector) || grid.frames.length !== grid.size[2]
                || grid.size.reduce((a,b) => a*b) > 64*1024*1024 || !(grid.idleSeconds > 0)) throw invalid;
            if (signal.aborted) return;
            gpu = renderer(canvas, grid.size);
            function authorized() {
                lastAccess = Date.now();
                clearTimeout(expiry);
                expiry = setTimeout(() => stop(denied), Math.min(grid.idleSeconds * 1000, 2147483647));
            }
            authorized();
            for (const [i,key] of grid.frames.entries()) {
                status.textContent = 'Loading CT ' + (i+1) + ' / ' + grid.frames.length;
                const response = await request('frame','application/octet-stream',key);
                const bytes = new Uint8Array(await response.arrayBuffer());
                try {
                    if (signal.aborted) return;
                    if (bytes.length !== 2*grid.size[0]*grid.size[1]) throw invalid;
                    gpu.write(i, bytes);
                    authorized();
                } finally { bytes.fill(0); }
            }
            view.appendChild(canvas);
            panel.hidden = false;
            close.textContent = 'Close 3D';
            interact(canvas,grid,gpu,signal,async () => {
                if (checking || Date.now()-lastAccess < Math.min(5000,grid.idleSeconds*500)) return;
                checking = true;
                try {
                    const res = await request('access','text/plain');
                    if (await res.text() !== 'OK') throw denied;
                    if (!signal.aborted) authorized();
                } catch { stop(denied); }
                finally { checking = false; }
            });
        } catch (error) {
            stop(typeof error === 'string' ? error : 'Cannot open this CT. Check access and the network, or use 2D below.');
        }
    }
    element('volume').hidden = false;
    open.addEventListener('click',start);
})();
